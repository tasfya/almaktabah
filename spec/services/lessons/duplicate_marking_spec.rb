require "rails_helper"

RSpec.describe Lessons::DuplicateMarking do
  let!(:site) { create(:domain, host: "localhost") }
  let(:series) { create(:series, published: true, published_at: 1.day.ago) }
  let(:mixed) { create(:series, published: true, published_at: 1.day.ago) }
  let!(:original) { create(:lesson, series: series, position: 1, published: true) }
  let!(:copy) { create(:lesson, series: mixed, position: 1, published: true) }
  let(:csv_path) { Rails.root.join("tmp/duplicates_#{SecureRandom.hex(4)}.csv") }
  let(:out) { StringIO.new }

  before { [ original, copy ].each { _1.assign_to(site) unless _1.assigned_to?(site) } }

  after { FileUtils.rm_f(csv_path) }

  def write_csv(rows)
    CSV.open(csv_path, "w") do |csv|
      csv << %w[lesson_id current_series_id duplicate_of_id how]
      rows.each { csv << _1 }
    end
  end

  it "unpublishes the copy and records the lesson it copies" do
    write_csv([ [ copy.id, mixed.id, original.id, "same checksum" ] ])

    described_class.new(csv_path, dry_run: false, out: out).call

    expect(copy.reload).not_to be_published
    expect(copy.duplicate_of).to eq(original)
    expect(copy).to be_duplicate
    expect(original.reload).to be_published
  end

  it "queues a search re-index of the copy's series on a real run only" do
    write_csv([ [ copy.id, mixed.id, original.id, "same checksum" ] ])

    expect { described_class.new(csv_path, dry_run: true, out: out).call }.not_to have_enqueued_job
    expect { described_class.new(csv_path, dry_run: false, out: out).call }
      .to have_enqueued_job(Typesense::TypesenseJob).with(mixed, "typesense_index!")
  end

  it "refuses a copy that earlier copies point to" do
    create(:lesson, series: mixed, position: 3, published: false, duplicate_of: copy)
    write_csv([ [ copy.id, mixed.id, original.id, "same checksum" ] ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /original of earlier copies/)
  end

  it "writes nothing on a dry run" do
    write_csv([ [ copy.id, mixed.id, original.id, "same checksum" ] ])

    described_class.new(csv_path, dry_run: true, out: out).call

    expect(copy.reload).to be_published
    expect(out.string).to include("dry run: nothing written")
  end

  it "refuses everything when an original is not served on any site" do
    other = create(:lesson, series: mixed, position: 2, published: true)
    hidden = create(:lesson, series: series, position: 2, published: false)
    write_csv([ [ copy.id, mixed.id, original.id, "same checksum" ], [ other.id, mixed.id, hidden.id, "same checksum" ] ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /not served/)
    expect(copy.reload).to be_published
  end

  it "refuses an original that is itself listed as a copy" do
    other = create(:lesson, series: mixed, position: 2, published: true)
    write_csv([ [ other.id, mixed.id, copy.id, "same checksum" ], [ copy.id, mixed.id, original.id, "same checksum" ] ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /itself listed/)
  end

  it "refuses a row whose lesson moved since the CSV was written" do
    write_csv([ [ copy.id, series.id, original.id, "same checksum" ] ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /changed since/)
  end
end
