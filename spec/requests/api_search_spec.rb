# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Public search API", type: :request do
  let!(:domain) { create(:domain, host: "localhost") }
  let(:json) { JSON.parse(response.body) }
  let(:result) { empty_mixed_search_result }

  before do
    host! "localhost"
    allow(TypesenseSearch::MixedSearchService).to receive(:new)
      .and_return(instance_double(TypesenseSearch::MixedSearchService, call: result))
  end

  def search(**params) = get("/api/search", params: params)

  describe "results" do
    let(:hit) do
      build_search_hit(type: :fatwa, id: "7", title: "زكاة الفطر", scholar_name: "ابن باز", url: "/fatwas/7").tap do |hit|
        hit.snippet = "… حكم <mark>زكاة</mark> &quot;الفطر&quot; …"
      end
    end
    let(:result) { build_mixed_search_result(hits: [ hit ], total: 12, page: 2, per_page: 5) }

    it "returns them as JSON without a token" do
      search(q: "زكاة")

      expect(response).to have_http_status(:ok)
      expect(json).to eq(
        "query" => "زكاة", "exact" => true, "total" => 12, "page" => 2, "per_page" => 5, "total_pages" => 3,
        "results" => [ {
          "type" => "fatwa", "id" => 7, "title" => "زكاة الفطر", "scholar" => "ابن باز",
          "url" => "http://localhost/fatwas/7", "excerpt" => "… حكم زكاة \"الفطر\" …",
          "audio_url" => nil, "video_url" => nil
        } ]
      )
    end

    it "is never cached" do
      search(q: "زكاة")

      expect(response.headers["Cache-Control"]).to eq("no-store")
    end

    it "says when they only come close to the query" do
      result.relaxed = true

      search(q: "زكاةة")

      expect(json["exact"]).to be(false)
    end

    it "shortens a long description when no passage matched" do
      long = build_search_hit(type: :book, title: "كتاب", description: "كلمة " * 500)
      result.grouped_hits[:mixed] = [ long ]

      search(q: "كتاب")

      expect(json["results"].first["excerpt"].length).to be <= 300
    end

    it "never announces more pages than it serves" do
      result.total_found = 100_000

      search(q: "زكاة")

      expect(json["total_pages"]).to eq(50)
    end
  end

  it "searches the requested site with the given filters" do
    search(q: " زكاة ", type: "Fatwa", scholar: "ابن باز", page: 3, per_page: 20)

    expect(TypesenseSearch::MixedSearchService).to have_received(:new).with(
      query: "زكاة", domain_id: domain.id, content_types: [ "fatwa" ], scholars: [ "ابن باز" ], page: 3, per_page: 20
    )
  end

  it "searches every type, 10 results a page, by default" do
    search(q: "زكاة")

    expect(TypesenseSearch::MixedSearchService).to have_received(:new).with(
      query: "زكاة", domain_id: domain.id, content_types: [], scholars: [], page: 1, per_page: 10
    )
  end

  describe "bad parameters" do
    {
      "no query" => {},
      "a blank query" => { q: "  " },
      "a wildcard, which would list the whole index" => { q: "*" },
      "a query that is not text" => { q: [ "زكاة" ] },
      "a query that is too long" => { q: "ا" * 201 },
      "an unknown type" => { q: "زكاة", type: "users" },
      "a type that is not text" => { q: "زكاة", type: [ "fatwa" ] },
      "a scholar that is not text" => { q: "زكاة", scholar: [ "ابن باز" ] },
      "page 0" => { q: "زكاة", page: 0 },
      "a page past the last one served" => { q: "زكاة", page: 51 },
      "a page that is not a number" => { q: "زكاة", page: "2x" },
      "too many results a page" => { q: "زكاة", per_page: 21 }
    }.each do |name, params|
      it "refuses #{name}" do
        search(**params)

        expect(response).to have_http_status(:bad_request)
        expect(json["error"]).to be_present
        expect(TypesenseSearch::MixedSearchService).not_to have_received(:new)
      end
    end
  end

  it "answers 404 in JSON on an unknown host" do
    host! "unknown.example.com"

    search(q: "زكاة")

    expect(response).to have_http_status(:not_found)
    expect(json["error"]).to be_present
  end

  it "answers 503 when the search engine fails" do
    result.failed = true

    search(q: "زكاة")

    expect(response).to have_http_status(:service_unavailable)
    expect(json["error"]).to be_present
  end

  [ Faraday::ConnectionFailed.new("refused"), Faraday::TimeoutError.new, Errno::ECONNREFUSED.new ].each do |error|
    it "answers 503 when the search engine is unreachable (#{error.class})" do
      service = instance_double(TypesenseSearch::MixedSearchService)
      allow(service).to receive(:call).and_raise(error)
      allow(TypesenseSearch::MixedSearchService).to receive(:new).and_return(service)

      search(q: "زكاة")

      expect(response).to have_http_status(:service_unavailable)
      expect(json["error"]).to be_present
    end
  end

  describe "rate limiting" do
    let(:counter) { ActiveSupport::Cache::MemoryStore.new }

    before do
      # Controllers capture the (null, in test) cache store when they load.
      allow(Api::SearchController.cache_store).to receive(:increment) { |*args, **opts| counter.increment(*args, **opts) }
    end

    def search_from(visitor)
      get "/api/search", params: { q: "زكاة" }, headers: { "X-Forwarded-For" => "172.71.178.144", "CF-Connecting-IP" => visitor }
    end

    it "stops an address after 60 requests, not its neighbours" do
      60.times { search_from("203.0.113.1") }
      expect(response).to have_http_status(:ok)

      search_from("203.0.113.1")
      expect(response).to have_http_status(:too_many_requests)
      expect(json["error"]).to be_present

      search_from("203.0.113.2")
      expect(response).to have_http_status(:ok)
    end

    it "counts an IPv6 visitor by their /64" do
      60.times { |n| search_from("2001:db8:0:1::#{n + 1}") }

      search_from("2001:db8:0:1::ffff")

      expect(response).to have_http_status(:too_many_requests)
    end
  end
end
