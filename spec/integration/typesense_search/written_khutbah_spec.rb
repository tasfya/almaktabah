# frozen_string_literal: true

require "rails_helper"

# A written khutbah has a PDF of its text and no recording. It must be indexed
# and listed as text, without an audio player in its result card.
RSpec.describe "Written khutbah in search", :typesense, type: :request do
  include_context "with tenant domain"

  let(:scholar) { create(:scholar, full_name: "Abdul Aziz") }

  def stored_document(record)
    TypesenseSearch::Client.instance.collections["Lecture"].documents[record.id.to_s].retrieve
  end

  def indexed(lecture)
    lecture.update!(domains: [ domain ])
    index_records(lecture)
    stored_document(lecture)
  end

  it "indexes a written khutbah as text, without an audio url" do
    document = indexed(create(:lecture, :written, title: "Written Khutbah", scholar: scholar))

    expect(document["media_type"]).to eq("text")
    expect(document["audio_url"]).to be_blank
  end

  it "keeps indexing a recorded lecture as audio" do
    document = indexed(create(:lecture, :with_final_audio, video: nil, title: "Recorded Khutbah", scholar: scholar))

    expect(document["media_type"]).to eq("audio")
    expect(document["audio_url"]).to be_present
  end

  it "keeps indexing a lecture with a video as video" do
    document = indexed(create(:lecture, :with_video, title: "Video Khutbah", scholar: scholar))

    expect(document["media_type"]).to eq("video")
  end

  it "finds a lecture by a phrase that only its written text contains" do
    lecture = create(:lecture, :written, title: "Bushra", description: nil, content: "<p>Rayyan gate of paradise</p>", scholar: scholar)
    indexed(lecture)

    result = TypesenseSearch::CollectionSearchService.new(collection: "lecture", query: "Rayyan", domain_id: domain.id).call

    expect(result.grouped_hits[:lectures].map(&:title)).to eq([ "Bushra" ])
  end

  it "ranks a title match above a match in the written text" do
    body_match = create(:lecture, :written, title: "Fasting", description: nil, content: "<p>Rayyan gate</p>", scholar: scholar)
    title_match = create(:lecture, :written, title: "Rayyan", description: nil, content: nil, scholar: scholar)
    indexed(body_match)
    indexed(title_match)

    result = TypesenseSearch::CollectionSearchService.new(collection: "lecture", query: "Rayyan", domain_id: domain.id).call

    expect(result.grouped_hits[:lectures].map(&:title)).to eq([ "Rayyan", "Fasting" ])
  end

  describe "search payload" do
    let(:long_text) { "<p>#{'Rayyan gate of paradise for those who fast. ' * 400}</p>" }

    def stored_fields(hit) = hit.instance_variable_get(:@document).keys

    def highlight_values(hit) = hit.highlights.map { |h| h["value"].to_s.size }

    before do
      indexed(create(:lecture, :written, title: "Bushra", description: nil, content: long_text, scholar: scholar))
      article = create(:article, title: "Article on fasting", content: "<p>Rayyan in an article body</p>", scholar: scholar)
      article.update!(domains: [ domain ])
      index_records(article)
    end

    it "leaves a lecture's full text out of listing hits, keeping a snippet" do
      hit = TypesenseSearch::CollectionSearchService.new(collection: "lecture", query: "Rayyan", domain_id: domain.id).call.grouped_hits[:lectures].first

      expect(stored_fields(hit)).not_to include("content_text")
      expect(highlight_values(hit).max.to_i).to be < 1000
      expect(hit.highlighted_description).to include("<mark>Rayyan</mark>")
    end

    it "leaves a lecture's full text out of mixed search hits" do
      hits = TypesenseSearch::MixedSearchService.new(query: "Rayyan", domain_id: domain.id).call.grouped_hits[:mixed]
      lecture = hits.find { |h| h.content_type == "lecture" }

      expect(stored_fields(lecture)).not_to include("content_text")
      expect(highlight_values(lecture).max.to_i).to be < 1000
      expect(hits.find { |h| h.content_type == "article" }.highlighted_description).to include("Rayyan")
    end

    it "leaves a lecture's full text out of the home browse, keeping article excerpts" do
      result = TypesenseSearch::HomeBrowseService.new(domain_id: domain.id).call

      expect(stored_fields(result.grouped_hits[:lectures].first)).not_to include("content_text")
      expect(result.grouped_hits[:articles].first.description).to include("Rayyan in an article body")
    end
  end

  it "lists a written khutbah without a player" do
    lecture = create(:lecture, :written, title: "Written Khutbah", scholar: scholar)
    indexed(lecture)

    get lectures_path, params: { q: "Written Khutbah" }

    expect(response).to have_http_status(:ok)
    card = html.css(".card").find { |c| c.text.include?("Written Khutbah") }
    expect(card).to be_present
    expect(card.at_css("form[action*='/play']")).to be_nil
  end
end
