# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Browsing by topic", type: :request do
  let!(:domain) { create(:domain, host: "localhost") }
  let(:scholar) { create(:scholar) }
  let(:collection_search) { instance_double(TypesenseSearch::CollectionSearchService, call: search_result) }
  let(:search_result) { empty_search_result }

  def fatwa(category, published_at: 1.day.ago, on: domain)
    create(:fatwa, :without_domain, scholar: scholar, category: category, published: true, published_at: published_at).tap do |f|
      f.assign_to(on)
    end
  end

  before do
    host! "localhost"
    allow(DomainContentTypesService).to receive(:for_domain).and_return([ { type: "fatwa", count: 5 } ])
    allow(TypesenseSearch::CollectionSearchService).to receive(:new).and_return(collection_search)
  end

  describe TopicCatalog do
    it "lists the site's topics with at least 2 items, without the uncategorized placeholder" do
      2.times { fatwa("عقيدة") }
      3.times { fatwa("فقه") }
      fatwa("موضوع وحيد")
      2.times { fatwa(TopicCatalog::UNCATEGORIZED) }
      2.times { fatwa("منهج", on: create(:domain)) }

      expect(TopicCatalog.for(domain, "fatwa").counts).to eq("فقه" => 3, "عقيدة" => 2)
    end

    it "offers a filter only when enough listed items sit outside the largest topic" do
      9.times { fatwa("فتاوى متنوعة") }
      2.times { fatwa("عقيدة") }
      catalog = -> { TopicCatalog.new(domain.id, "fatwa") }

      expect(catalog.call.filter_counts).to be_empty

      fatwa("فقه")
      fatwa("فقه")
      expect(catalog.call.filter_counts).to eq(catalog.call.counts)
    end

    it "counts only series with a published lesson, as the listing does" do
      listed = create_list(:series, 2, scholar: scholar, category: "شروح")
      listed.each { |series| create(:lesson, series: series, published: true, published_at: 1.day.ago) }
      create(:series, scholar: scholar, category: "شروح")
      create(:series, scholar: scholar, category: "مفرغ")
      create(:series, scholar: scholar, category: "مفرغ")
      Series.find_each { |series| series.assign_to(domain) }

      expect(TopicCatalog.for(domain, "series").counts).to eq("شروح" => 2)
    end

    it "relates the items published just before a record, topped up with the newest" do
      older = [ fatwa("فقه", published_at: 3.days.ago), fatwa("فقه", published_at: 4.days.ago) ]
      newest = fatwa("فقه", published_at: 1.hour.ago)
      current = fatwa("فقه", published_at: 2.days.ago)

      expect(TopicCatalog.for(domain, "fatwa").related(current, limit: 3)).to eq(older + [ newest ])
    end
  end

  describe "the fatwas listing" do
    before do
      2.times { fatwa("عقيدة") }
      2.times { fatwa("فقه") }
    end

    it "passes the chosen topics to the search" do
      get fatwas_path, params: { topics: [ "عقيدة" ] }

      expect(TypesenseSearch::CollectionSearchService).to have_received(:new).with(hash_including(topics: [ "عقيدة" ]))
    end

    it "ignores a topics param that isn't a list of strings" do
      get "#{fatwas_path}?topics[a]=b"

      expect(response).to have_http_status(:ok)
      expect(TypesenseSearch::CollectionSearchService).to have_received(:new).with(hash_including(topics: []))
    end

    it "offers the site's topics as a filter, with counts" do
      get fatwas_path

      filter = html.at_css("[data-topic-filter]")
      expect(filter.css("input[name='topics[]']").map { _1["value"] }).to eq([ "عقيدة", "فقه" ])
      expect(filter.text).to include("2")
    end

    it "offers no topic filter when most fatwas sit in one catch-all topic or none" do
      6.times { fatwa("فتاوى متنوعة") }
      14.times { fatwa(nil) }
      get fatwas_path

      expect(html.at_css("[data-topic-filter]")).to be_nil
    end

    it "still shows and clears an active topic when the filter is hidden" do
      6.times { fatwa("فتاوى متنوعة") }
      14.times { fatwa(nil) }
      get fatwas_path, params: { topics: [ "عقيدة" ] }

      checked = html.css("[data-topic-filter] input[name='topics[]'][checked]").map { _1["value"] }.uniq
      expect(checked).to eq([ "عقيدة" ])
    end

    it "keeps an active topic checked even when it isn't offered" do
      get fatwas_path, params: { topics: [ "موضوع قديم" ] }

      checked = html.css("[data-topic-filter] input[name='topics[]'][checked]").map { _1["value"] }
      expect(checked).to include("موضوع قديم")
    end

    it "hides the counts while a query narrows the list" do
      get fatwas_path, params: { q: "صلاة" }

      expect(html.at_css("[data-topic-filter] .badge")).to be_nil
    end

    it "is noindex, follow when filtered by topic" do
      get fatwas_path, params: { topics: [ "عقيدة" ] }

      expect(html.at_css("meta[name='robots']")["content"]).to include("noindex")
    end

    it "keeps the topic in the pagination links" do
      hits = Array.new(15) { |i| build_search_hit(type: :fatwa, title: "فتوى #{i}") }
      allow(collection_search).to receive(:call).and_return(build_search_result(hits_by_type: { fatwas: hits }, total: 40, per_page: 15))
      get fatwas_path, params: { topics: [ "عقيدة" ] }

      page_links = html.css("a[href*='page=2']").map { _1["href"] }
      expect(page_links).not_to be_empty
      expect(page_links).to all(include({ topics: [ "عقيدة" ] }.to_query))
    end

    it "is not cached when a topic finds nothing" do
      get fatwas_path, params: { topics: [ "عقيدة" ] }

      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "leaves the unfiltered listing indexable" do
      allow(collection_search).to receive(:call).and_return(build_search_result(hits_by_type: { fatwas: [ build_search_hit(type: :fatwa, title: "فتوى") ] }))
      get fatwas_path

      expect(html.at_css("meta[name='robots'][content*='noindex']")).to be_nil
    end
  end

  describe "a fatwa page" do
    let!(:current) { fatwa("عقيدة", published_at: 2.days.ago) }
    let!(:sibling) { fatwa("عقيدة", published_at: 3.days.ago) }

    it "links the topic chip to the listing filtered by it" do
      get fatwa_path(scholar, current)

      chip = html.at_css("a[data-topic-chip]")
      expect(chip.text).to eq("عقيدة")
      expect(chip["href"]).to eq("#{fatwas_path}?#{{ topics: [ "عقيدة" ] }.to_query}")
      expect(chip["data-turbo-frame"]).to eq("_top")
    end

    it "shows more in the same topic" do
      get fatwa_path(scholar, current)

      section = html.at_css("[data-more-in-topic]")
      expect(section.text).to include(I18n.t("topics.more_in_topic"))
      expect(section.css("li a").map(&:text)).to eq([ sibling.title ])
    end

    it "leaves an uncategorized fatwa's chip unlinked and shows no related block" do
      2.times { fatwa(TopicCatalog::UNCATEGORIZED) }
      plain = fatwa(TopicCatalog::UNCATEGORIZED)
      get fatwa_path(scholar, plain)

      expect(html.at_css("a[data-topic-chip]")).to be_nil
      expect(response.body).to include(TopicCatalog::UNCATEGORIZED)
      expect(html.at_css("[data-more-in-topic]")).to be_nil
    end
  end
end
