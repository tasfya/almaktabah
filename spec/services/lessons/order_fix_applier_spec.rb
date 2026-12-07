require "rails_helper"

RSpec.describe Lessons::OrderFixApplier do
  let(:series) { create(:series) }
  let!(:chapter_two) { create(:lesson, :with_final_audio, series: series, position: 1, title: "باب فضل التوحيد") }
  let!(:chapter_one) { create(:lesson, :with_final_audio, series: series, position: 2).tap { _1.update_column(:title, "2222") } }
  let(:csv_path) { Rails.root.join("tmp/order_fix_#{SecureRandom.hex(4)}.csv") }
  let(:out) { StringIO.new }

  after { FileUtils.rm_f(csv_path) }

  def write_csv(rows)
    CSV.open(csv_path, "w") do |csv|
      csv << %w[series_id lesson_id current_position current_title new_position new_title]
      rows.each { csv << _1 }
    end
  end

  def swap_rows(chapter_one_title: "2222", new_title: "باب كتاب التوحيد")
    [ [ series.id, chapter_one.id, 2, chapter_one_title, 1, new_title ],
      [ series.id, chapter_two.id, 1, "باب فضل التوحيد", 2, "" ] ]
  end

  it "swaps positions and renames, keeping ids" do
    write_csv(swap_rows)

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.not_to have_enqueued_job
    expect(series.lessons.in_series_order.pluck(:id, :position, :title)).to eq([
      [ chapter_one.id, 1, "باب كتاب التوحيد" ], [ chapter_two.id, 2, "باب فضل التوحيد" ]
    ])
    expect(out.string).to include("position 2 → 1 «2222» → «باب كتاب التوحيد»")
  end

  it "writes nothing on a dry run" do
    write_csv(swap_rows)

    described_class.new(csv_path, dry_run: true, out: out).call

    expect(series.lessons.in_series_order.pluck(:id, :title)).to eq([ [ chapter_two.id, "باب فضل التوحيد" ], [ chapter_one.id, "2222" ] ])
    expect(out.string).to include("dry run: nothing written")
  end

  it "refuses the whole file when a lesson changed since the CSV was written" do
    write_csv(swap_rows(chapter_one_title: "older title"))

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(described_class::Invalid, /changed/)
    expect(chapter_two.reload.position).to eq(1)
  end

  it "refuses a placeholder as the new title and rolls everything back" do
    write_csv(swap_rows(new_title: "3333"))

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(ActiveRecord::RecordInvalid)
    expect(series.lessons.in_series_order.pluck(:id)).to eq([ chapter_two.id, chapter_one.id ])
  end

  it "refuses a position another lesson of the series keeps" do
    other = create(:lesson, series: series, position: 3)
    write_csv([ [ series.id, chapter_one.id, 2, "2222", 3, "" ] ])

    expect { described_class.new(csv_path, dry_run: false, out: out).call }.to raise_error(ActiveRecord::RecordInvalid)
    expect(other.reload.position).to eq(3)
  end

  it "applies the reviewed fix file of the Tawhid series" do
    rows = CSV.read(Rails.root.join("data/fixes/781_series_order.csv"), headers: true)

    expect(rows.size).to eq(82)
    expect(rows.group_by { _1["series_id"] }.transform_values { |list| list.map { _1["new_position"] }.uniq.size == list.size }.values).to all(be(true))
    expect(rows.map { _1["new_title"] }.reject(&:blank?)).to all(satisfy { !Lesson.placeholder_title?(_1) })
  end
end
