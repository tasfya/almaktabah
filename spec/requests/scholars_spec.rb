# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Scholars", type: :request do
  let!(:hub) { create(:domain, name: Domain::ILM_NAME, host: "localhost", title: "العلم") }
  let!(:scholar_site) { create(:domain, name: "fawzan", host: "fawzan.example.test") }
  let!(:fawzan) { create(:scholar, full_name: "صالح بن فوزان الفوزان", site_domain: scholar_site) }
  let!(:uthaymin) { create(:scholar, full_name: "محمد بن صالح العثيمين") }
  let!(:silent) { create(:scholar, full_name: "عالم بلا محتوى") }
  let(:counts) { { fawzan.id => { "fatwa" => 1200, "series" => 3 }, uthaymin.id => { "lecture" => 4 } } }

  before do
    host! "localhost"
    allow(DomainContentTypesService).to receive(:for_domain).and_return([ { type: "fatwa", count: 1204 } ])
    allow(ScholarCountsService).to receive(:for_domain) do |_domain_id, scholar_id: nil|
      scholar_id ? counts.slice(scholar_id) : counts
    end
  end

  describe "GET /العلماء" do
    it "is the Arabic path" do
      expect(scholars_path).to eq("/#{URI::DEFAULT_PARSER.escape("العلماء")}")
    end

    it "lists every scholar with content on the hub, with their counts" do
      get scholars_path

      expect(response).to have_http_status(:ok)
      cards = html.css("[data-scholars] > li")
      expect(cards.map { |card| card.at_css("h2").text.strip }).to contain_exactly(fawzan.name, uthaymin.name)
      expect(response.body).not_to include(silent.name)
      fawzan_card = cards.find { |card| card.text.include?(fawzan.name) }
      expect(fawzan_card.text).to include("1,200")
    end

    it "links a scholar with a site to that site, and the others to their landing page" do
      get scholars_path

      links = html.css("[data-scholars] h2 a").to_h { |a| [ a.text.strip, a["href"] ] }
      expect(links[fawzan.name]).to eq("http://fawzan.example.test/")
      expect(links[uthaymin.name]).to eq(scholar_path(uthaymin))
    end

    it "is linked from the hub's menu and footer" do
      get scholars_path

      expect(html.css("header a[href='#{scholars_path}']")).to be_present
      expect(html.css("footer a[href='#{scholars_path}']")).to be_present
    end

    it "is not cached when Typesense fails" do
      allow(ScholarCountsService).to receive(:for_domain).and_return(nil)
      get scholars_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "is not a page on a scholar's own site" do
      host! "fawzan.example.test"
      get scholars_path

      expect(response).to have_http_status(:not_found)
      expect(html.at_css("h1").text).to eq(I18n.t("not_found_page.title"))
    end
  end

  describe "GET /:scholar_slug" do
    it "is the scholar's slug, the prefix of their item URLs" do
      expect(scholar_path(uthaymin)).to eq("/#{URI::DEFAULT_PARSER.escape(uthaymin.slug)}")
      expect(scholar_path(uthaymin.slug)).to eq(scholar_path(uthaymin))
    end

    it "shows the scholar's name, bio and content linked to the filtered listings" do
      get scholar_path(fawzan)

      expect(response).to have_http_status(:ok)
      expect(html.at_css("h1").text.strip).to eq(fawzan.name)
      expect(response.body).to include(fawzan.bio.to_plain_text)
      hrefs = html.css("[data-scholar-content] a").map { |a| a["href"] }
      expect(hrefs).to contain_exactly(
        "#{fatwas_path}?#{{ scholars: [ fawzan.name ] }.to_query}",
        "#{series_index_path}?#{{ scholars: [ fawzan.name ] }.to_query}"
      )
      expect(html.at_css("a[href='http://fawzan.example.test/']")).to be_present
    end

    it "redirects an old slug to the current one" do
      old_slug = fawzan.slug
      fawzan.update!(full_name: "صالح بن فوزان بن عبد الله الفوزان")

      get "/#{URI::DEFAULT_PARSER.escape(old_slug)}"

      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to(scholar_path(fawzan.reload))
    end

    it "answers the Arabic 404 for a scholar with no content on this site" do
      get scholar_path(silent)

      expect(response).to have_http_status(:not_found)
      expect(html.at_css("h1").text).to eq(I18n.t("not_found_page.title"))
    end

    it "answers the Arabic 404 for an unpublished scholar" do
      uthaymin.update!(published: false)
      get scholar_path(uthaymin)

      expect(response).to have_http_status(:not_found)
    end

    it "answers the Arabic 404 for an unknown one-segment path" do
      get "/no-such-scholar"

      expect(response).to have_http_status(:not_found)
      expect(html.at_css("h1").text).to eq(I18n.t("not_found_page.title"))
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "leaves the other one-segment paths alone" do
      get "/about"
      expect(response).to have_http_status(:ok)

      get "/up"
      expect(response).to have_http_status(:ok)

      get "/lectures"
      expect(response).to have_http_status(:moved_permanently)

      get "/robots.txt"
      expect(response).to have_http_status(:ok)
    end
  end

  describe "scholar names" do
    let(:fatwa) { create(:fatwa, scholar: fawzan, published: true, published_at: 1.day.ago) }

    before { create(:domain_assignment, domain: hub, assignable: fatwa) }

    it "link to the landing page on the hub" do
      get fatwa_path(fawzan, fatwa)

      link = html.at_css("a[href='#{scholar_path(fawzan)}']")
      expect(link.text).to eq(fawzan.name)
      expect(link["data-turbo-frame"]).to eq("_top")
    end

    it "stay plain text on a scholar's own site" do
      create(:domain_assignment, domain: scholar_site, assignable: fatwa)
      host! "fawzan.example.test"
      get fatwa_path(fawzan, fatwa)

      expect(response).to have_http_status(:ok)
      expect(html.at_css("a[href='#{scholar_path(fawzan)}']")).to be_nil
      expect(response.body).to include(fawzan.name)
    end
  end

  describe "hub footer" do
    it "names the library, not one sheikh" do
      get scholars_path

      expect(html.at_css("footer").text).to include(I18n.t("footer.hub_copyright", site: "العلم"))
      expect(html.at_css("footer").text).not_to include("موقع فضيلة الشيخ")
    end
  end
end
