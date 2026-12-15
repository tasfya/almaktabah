# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Public search API on a real index", :typesense, type: :request do
  let(:domain) { create(:domain, host: "mine.example.com") }
  let(:other_domain) { create(:domain, host: "theirs.example.com") }

  def publish(title, on:)
    create(:fatwa, title: title).tap do |fatwa|
      fatwa.update!(domains: [ on ])
      index_records(fatwa)
    end
  end

  it "returns only the requested site's records, with links that open" do
    mine = publish("حكم زكاة الفطر", on: domain)
    publish("وقت زكاة الفطر", on: other_domain)
    host! domain.host

    get "/api/search", params: { q: "زكاة الفطر", type: "fatwa" }

    results = JSON.parse(response.body)["results"]
    expect(results.pluck("id")).to eq([ mine.id ])

    get results.first["url"]
    expect(response).to have_http_status(:ok)
  end
end
