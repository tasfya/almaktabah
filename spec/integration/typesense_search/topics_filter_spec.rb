# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Topic filter", :typesense do
  let(:scholar) { create(:scholar) }

  def fatwa(title, category) = create(:fatwa, title: title, category: category, scholar: scholar, audio: nil, video: nil)

  it "lists only the records of the given topics" do
    prayer = fatwa("حكم تارك الصلاة", "الصلاة")
    zakat = fatwa("نصاب الزكاة", "الزكاة")
    index_records(prayer, zakat, fatwa("بلا موضوع", nil))

    result = TypesenseSearch::CollectionSearchService.new(collection: "fatwa", topics: [ "الصلاة" ]).call
    expect(result.grouped_hits[:fatwas].map(&:title)).to eq([ "حكم تارك الصلاة" ])

    both = TypesenseSearch::CollectionSearchService.new(collection: "fatwa", topics: %w[الصلاة الزكاة]).call
    expect(both.grouped_hits[:fatwas].map(&:title)).to contain_exactly("حكم تارك الصلاة", "نصاب الزكاة")
  end

  it "logs and returns nothing on a collection built before the category field" do
    client = TypesenseSearch::Client.instance
    client.collections["Fatwa"].delete
    legacy = Fatwa.typesense_settings.get_setting(:predefined_fields).reject { |f| f["name"] == "category" }
    client.collections.create("name" => "Fatwa", "fields" => legacy)
    allow(Rails.logger).to receive(:error)

    result = TypesenseSearch::CollectionSearchService.new(collection: "fatwa", topics: [ "الصلاة" ]).call

    expect(result.total_found).to eq(0)
    expect(Rails.logger).to have_received(:error).with(/Typesense collection search error/)
  end

  it "indexes the category of every collection that has one" do
    lecture = create(:lecture, category: "التوحيد", scholar: scholar, audio: nil, video: nil, thumbnail: nil)
    index_records(lecture)

    document = TypesenseSearch::Client.instance.collections["Lecture"].documents[lecture.id.to_s].retrieve
    expect(document["category"]).to eq("التوحيد")
  end
end
