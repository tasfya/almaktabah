require "rails_helper"

RSpec.describe Lessons::Reattribution do
  let!(:site) { create(:domain, host: "localhost", name: Domain::ILM_NAME) }
  let(:owner) { create(:scholar) }
  let(:other) { create(:scholar) }
  let!(:merged) { create(:series, scholar: owner, title: "شرح العقيدة التدمرية", published: true, published_at: 1.day.ago) }
  let!(:own_lesson) { create(:lesson, series: merged, position: 1, published: true) }
  let!(:moved_one) { create(:lesson, series: merged, position: 2, published: true) }
  let!(:moved_two) { create(:lesson, series: merged, position: 3, published: true) }
  let(:csv_path) { Rails.root.join("tmp/reattribution_#{SecureRandom.hex(4)}.csv") }
  let(:out) { StringIO.new }

  before { [ own_lesson, moved_one, moved_two ].each { _1.assign_to(site) unless _1.assigned_to?(site) } }

  after { FileUtils.rm_f(csv_path) }

  def write_csv(rows)
    CSV.open(csv_path, "w") do |csv|
      csv << %w[lesson_id current_series_id current_position target_scholar_id target_scholar target_series_title
                target_position similar_series_ids decision reason mimham_id]
      rows.each { csv << _1 }
    end
  end

  def move_row(lesson, position:, decision: "move", reason: "", current_position: lesson.position)
    [ lesson.id, merged.id, current_position, other.id, other.name, "شرح العقيدة التدمرية", position, "", decision, reason, 1 ]
  end

  it "moves the rows into a new published series of the right scholar on the same sites, keeping ids and positions" do
    write_csv([ move_row(moved_one, position: 2), move_row(moved_two, position: 3) ])

    described_class.new(csv_path, dry_run: false, out: out).call

    target = Series.find_by!(scholar: other, title: "شرح العقيدة التدمرية")
    expect(target).to be_published
    expect(target.domains).to contain_exactly(site)
    expect(target.lessons.order(:position).pluck(:id, :position)).to eq([ [ moved_one.id, 2 ], [ moved_two.id, 3 ] ])
    expect(own_lesson.reload.series).to eq(merged)
    expect(moved_one.reload).to be_served_on(site)
  end

  it "queues a search re-index of the series it touched" do
    write_csv([ move_row(moved_one, position: 2) ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }
      .to have_enqueued_job(Typesense::TypesenseJob).with(merged, "typesense_index!")
  end

  it "writes and queues nothing on a dry run" do
    write_csv([ move_row(moved_one, position: 2) ])

    expect { described_class.new(csv_path, dry_run: true, out: out).call }
      .not_to have_enqueued_job
    expect(Series.where(scholar: other)).to be_empty
    expect(moved_one.reload.series).to eq(merged)
    expect(out.string).to include("dry run: nothing written")
  end

  it "skips and lists the rows that need a decision" do
    write_csv([ move_row(moved_one, position: 2), move_row(moved_two, position: 3, decision: "needs_decision", reason: "similar series exists") ])

    described_class.new(csv_path, dry_run: false, out: out).call

    expect(moved_two.reload.series).to eq(merged)
    expect(out.string).to include("needs a decision (similar series exists): 1 lessons")
  end

  it "only touches the series given" do
    write_csv([ move_row(moved_one, position: 2) ])

    described_class.new(csv_path, dry_run: false, series_ids: [ merged.id + 1 ], out: out).call

    expect(moved_one.reload.series).to eq(merged)
  end

  it "refuses everything when a row no longer matches the lesson" do
    write_csv([ move_row(moved_one, position: 2), move_row(moved_two, position: 3, current_position: 9) ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /changed since/)
    expect(moved_one.reload.series).to eq(merged)
    expect(Series.where(scholar: other)).to be_empty
  end

  it "skips rows a previous run already applied, so the full run can follow a pilot" do
    write_csv([ move_row(moved_one, position: 2), move_row(moved_two, position: 3) ])
    described_class.new(csv_path, dry_run: false, out: out).call

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.not_to raise_error
    expect(out.string).to include("already moved: 2 lessons")
  end

  it "moves the series and its lessons off the old scholar's site and onto the new scholar's" do
    old_site = create(:domain, host: "owner.example.test")
    new_site = create(:domain, host: "other.example.test")
    owner.update!(site_domain: old_site)
    other.update!(site_domain: new_site)
    [ merged, own_lesson, moved_one ].each { _1.domain_assignments.create!(domain: old_site) }
    write_csv([ move_row(moved_one, position: 2) ])

    described_class.new(csv_path, dry_run: false, out: out).call

    expect(Series.find_by!(scholar: other).domains).to contain_exactly(site, new_site)
    expect(moved_one.reload.domains).to contain_exactly(site, new_site)
    expect(own_lesson.reload.domains).to contain_exactly(site, old_site)
    expect(out.string).to include("sites: 1 lessons removed from owner.example.test", "sites: 1 lessons added to other.example.test",
                                  "sites: 1 series added to other.example.test")
  end

  it "refuses to merge into an existing series that holds other lessons" do
    existing = create(:series, scholar: other, title: "شرح العقيدة التدمرية", published: true, published_at: 1.day.ago)
    create(:lesson, series: existing, position: 1)
    write_csv([ move_row(moved_one, position: 2) ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /already holds 1 other/)
  end

  it "refuses to move served lessons into an existing unpublished series" do
    create(:series, scholar: other, title: "شرح العقيدة التدمرية", published: false)
    write_csv([ move_row(moved_one, position: 2) ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /is unpublished/)
    expect(moved_one.reload.series).to eq(merged)
  end

  it "merges rows marked merge into the scholar's existing series" do
    existing = create(:series, scholar: other, title: "شرح العقيدة التدمرية", published: true, published_at: 1.day.ago)
    create(:lesson, series: existing, position: 1)
    row = move_row(moved_one, position: 2)
    row[8] = "merge"
    write_csv([ row ])

    described_class.new(csv_path, dry_run: false, out: out).call

    expect(moved_one.reload.series).to eq(existing)
    expect(moved_one.position).to eq(2)
  end

  it "refuses to merge lessons of an unpublished source series" do
    create(:series, scholar: other, title: "شرح العقيدة التدمرية", published: true, published_at: 1.day.ago)
    merged.update!(published: false)
    row = move_row(moved_one, position: 2)
    row[8] = "merge"
    write_csv([ row ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /is unpublished/)
    expect(moved_one.reload.series).to eq(merged)
  end

  it "refuses a group that mixes move and merge" do
    create(:series, scholar: other, title: "شرح العقيدة التدمرية", published: true, published_at: 1.day.ago)
    row = move_row(moved_one, position: 2)
    row[8] = "merge"
    write_csv([ row, move_row(moved_two, position: 3) ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /all move or all merge/)
  end

  it "reports a source series left without lessons" do
    write_csv([ move_row(own_lesson, position: 1), move_row(moved_one, position: 2), move_row(moved_two, position: 3) ])

    described_class.new(csv_path, dry_run: true, out: out).call

    expect(out.string).to include("series #{merged.id} «شرح العقيدة التدمرية» has no lessons left (still published)")
  end
end
