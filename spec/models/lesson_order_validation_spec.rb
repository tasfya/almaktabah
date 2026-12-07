require "rails_helper"

RSpec.describe Lesson, "titles and positions" do
  let(:series) { create(:series) }

  describe ".placeholder_title?" do
    it "flags digit-only titles and one repeated character" do
      [ "2222222222222222222222", "٣٣٣", "333 333", "12", "----", "ـــــ", "aaaa" ].each do |title|
        expect(described_class.placeholder_title?(title)).to be(true), title
      end
    end

    it "accepts real titles, numbered or not" do
      [ "الدرس 1", "12. باب فضل التوحيد", "شرح", "التوحيد2" ].each do |title|
        expect(described_class.placeholder_title?(title)).to be(false), title
      end
    end
  end

  it "refuses a placeholder title" do
    lesson = build(:lesson, series: series, title: "2222")

    expect(lesson).not_to be_valid
    expect(lesson.errors.details[:title]).to include(error: :placeholder)
  end

  it "refuses renaming a lesson to a placeholder, but still saves one that already has such a title" do
    lesson = create(:lesson, series: series)
    expect(lesson.update(title: "4444")).to be(false)

    lesson.update_column(:title, "4444")
    expect(lesson.reload.update(description: "fixed later")).to be(true)
  end

  it "puts a lesson without a position at the end of its series" do
    create(:lesson, series: series, position: 7)

    expect(create(:lesson, series: series, position: nil).position).to eq(8)
  end

  it "refuses a position another lesson of the series has, not one of another series" do
    create(:lesson, series: series, position: 3)

    expect(build(:lesson, series: series, position: 3)).not_to be_valid
    expect(build(:lesson, series: create(:series), position: 3)).to be_valid
  end

  it "still saves a lesson that shares a position from before the validation" do
    create(:lesson, series: series, position: 3)
    legacy = create(:lesson, series: series, position: 4)
    legacy.update_column(:position, 3)

    expect(legacy.reload.update(title: "عنوان جديد")).to be(true)
  end

  describe ".in_series_order and .listed_before" do
    it "orders by position, then id, with missing positions last" do
      first = create(:lesson, series: series, position: 2)
      tie = create(:lesson, series: series, position: 5).tap { _1.update_column(:position, 2) }
      missing = create(:lesson, series: series).tap { _1.update_column(:position, nil) }
      start = create(:lesson, series: series, position: 1)

      expect(series.lessons.in_series_order).to eq([ start, first, tie, missing ])
      expect(series.lessons.listed_before(tie)).to contain_exactly(start, first)
      expect(series.lessons.listed_before(missing).count).to eq(3)
    end
  end

  describe "#previous_in_series and #next_in_series" do
    let(:domain) { create(:domain) }

    def listed(**attrs)
      create(:lesson, series: series, **attrs).tap { |l| l.update!(domains: [ domain ]) }
    end

    it "follows the series order across ties and missing positions, and skips unlisted lessons" do
      first = listed(position: 2)
      tie = listed(position: 5).tap { _1.update_column(:position, 2) }
      missing = listed.tap { _1.update_column(:position, nil) }
      start = listed(position: 1)
      create(:lesson, series: series, position: 3)
      listed(position: 4, published: false)

      expect([ start, first, tie, missing ].map { _1.previous_in_series(domain.id) }).to eq([ nil, start, first, tie ])
      expect([ start, first, tie, missing ].map { _1.next_in_series(domain.id) }).to eq([ first, tie, missing, nil ])
    end
  end
end
