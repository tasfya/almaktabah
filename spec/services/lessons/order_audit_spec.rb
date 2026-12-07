require "rails_helper"

RSpec.describe Lessons::OrderAudit do
  let(:series) { create(:series, title: "شرح القواعد الأربع") }

  def kinds = described_class.new(out: StringIO.new).call.group_by(&:kind).transform_values { |list| list.map(&:series) }

  it "reads the lesson number of a title, not digits glued to a word" do
    expect(described_class.title_number("14. شرح القواعد الأربع")).to eq(14)
    expect(described_class.title_number("الدرس ١٢")).to eq(12)
    expect(described_class.title_number("شرح كتاب التوحيد (3)")).to eq(3)
    expect(described_class.title_number("شرح كتاب التوحيد2")).to be_nil
  end

  it "reports placeholder titles, sentinel and copied positions, and numbered titles out of position order" do
    create(:lesson, series: series, position: 1, title: "01. مقدمة")
    create(:lesson, series: series, position: 2, title: "03. الثالث")
    create(:lesson, series: series, position: 3, title: "02. الثاني")
    placeholder = create(:lesson, series: series, position: 4).tap { _1.update_columns(title: "2222", description: "2222") }
    create(:lesson, series: series, position: 9999)
    placeholder.update_column(:position, placeholder.id + 100)
    placeholder.update_column(:id, placeholder.id + 100)

    found = kinds

    expect(found[:placeholder_lesson_titles]).to eq([ series ])
    expect(found[:placeholder_lesson_descriptions]).to eq([ series ])
    expect(found[:sentinel_or_missing_position]).to eq([ series ])
    expect(found[:position_copied_from_id]).to eq([ series ])
    expect(found[:title_numbers_partly_out_of_order]).to eq([ series ])
  end

  it "calls a series whose every title carries a distinct number a clear case" do
    [ 1, 3, 2 ].each_with_index { |n, i| create(:lesson, series: series, position: i + 1, title: "#{n}. باب") }

    expect(kinds[:title_numbers_contradict_positions]).to eq([ series ])
  end

  it "reports nothing for a series in order" do
    [ 1, 2, 3 ].each { |n| create(:lesson, series: series, position: n, title: "الدرس #{n}") }

    expect(kinds).to be_empty
  end
end
