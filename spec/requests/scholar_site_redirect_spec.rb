require "rails_helper"

RSpec.describe "A scholar site's links to records it no longer serves", type: :request do
  let!(:hub) { create(:domain, host: "ilm.example.test", name: Domain::ILM_NAME) }
  let!(:site) { create(:domain, host: "ubayd.example.test") }
  let!(:site_scholar) { create(:scholar, site_domain: site) }
  let(:other) { create(:scholar) }

  before { Rails.cache.delete("ilm_domain") }

  def on_hub(record)
    record.tap { |r| r.update!(domains: [ hub ]) }
  end

  {
    lecture: ->(r) { lecture_path(r.scholar, r, kind: r.kind_for_url) },
    series: ->(r) { series_path(r.scholar, r) },
    fatwa: ->(r) { fatwa_path(r.scholar, r) },
    book: ->(r) { book_path(r.scholar, r) },
    article: ->(r) { article_path(r.scholar, r) },
    news: ->(r) { news_path(r.scholar, r) }
  }.each do |factory, path|
    it "moves a #{factory} served on the hub there permanently" do
      record = on_hub(create(factory, scholar: other, published: true, published_at: 1.day.ago))
      host! site.host

      get instance_exec(record, &path)

      expect(response).to have_http_status(:moved_permanently)
      expect(response.location).to eq("http://#{hub.host}#{instance_exec(record, &path)}")
    end
  end

  it "moves an old numeric series URL to the hub, which then redirects to the slug URL" do
    record = on_hub(create(:series, scholar: other, published: true, published_at: 1.day.ago))
    host! site.host

    get "/series/#{record.id}"

    expect(response).to have_http_status(:moved_permanently)
    expect(response.location).to eq("http://#{hub.host}/series/#{record.id}")
  end

  it "moves a record to its scholar's own default site when that site serves it" do
    home = create(:domain, host: "home.example.test")
    other.update!(default_domain: home)
    record = create(:fatwa, scholar: other, published: true, published_at: 1.day.ago).tap { |r| r.update!(domains: [ home ]) }
    host! site.host

    get fatwa_path(record.scholar, record)

    expect(response.location).to eq("http://#{home.host}#{fatwa_path(record.scholar, record)}")
  end

  it "answers 404 when the URL names another scholar" do
    record = on_hub(create(:fatwa, scholar: other, published: true, published_at: 1.day.ago))
    host! site.host

    get fatwa_path(site_scholar, record)

    expect(response).to have_http_status(:not_found)
  end

  it "keeps the query string" do
    record = on_hub(create(:fatwa, scholar: other, published: true, published_at: 1.day.ago))
    host! site.host

    get fatwa_path(record.scholar, record, page: 2)

    expect(response.location).to eq("http://#{hub.host}#{fatwa_path(record.scholar, record, page: 2)}")
  end

  it "answers 404 when no other site serves the record, so nothing loops" do
    record = create(:fatwa, scholar: other, published: true, published_at: 1.day.ago).tap { |r| r.update!(domains: []) }
    host! site.host

    get fatwa_path(record.scholar, record)

    expect(response).to have_http_status(:not_found)
  end

  it "answers 404 for an unpublished record" do
    record = on_hub(create(:fatwa, scholar: other, published: false))
    host! site.host

    get fatwa_path(record.scholar, record)

    expect(response).to have_http_status(:not_found)
  end

  it "answers 404 on a site that is no scholar's site" do
    plain = create(:domain, host: "plain.example.test")
    record = on_hub(create(:fatwa, scholar: other, published: true, published_at: 1.day.ago))
    host! plain.host

    get fatwa_path(record.scholar, record)

    expect(response).to have_http_status(:not_found)
  end
end
