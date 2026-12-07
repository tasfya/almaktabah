# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Unknown routes", type: :request do
  let!(:domain) { create(:domain, host: "localhost", title: "موقع الشيخ") }

  before do
    allow(DomainContentTypesService).to receive(:for_domain).and_return([ { type: "series", count: 3 } ])
  end

  context "on a site's host" do
    before { host! "localhost" }

    it "renders the Arabic not-found page in the site layout with a 404" do
      get "/this-page-does-not-exist"

      expect(response).to have_http_status(:not_found)
      expect(response.media_type).to eq("text/html")
      expect(html.at_css("h1").text).to eq(I18n.t("not_found_page.title"))
      expect(html.at_css("header")).to be_present
      expect(html.at_css("title").text).to include(domain.title)
      expect(response.body).not_to include("If you're the application owner")
    end

    it "is never cached" do
      get "/this-page-does-not-exist"

      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Cache-Control"]).not_to include("public")
    end

    it "offers a search and links to the main sections of the requesting site" do
      get "/this-page-does-not-exist"

      expect(html.at_css("form[role='search'][action='#{root_path}'] input[name='q']")).to be_present
      expect(DomainContentTypesService).to have_received(:for_domain).with(domain.id).at_least(:once)
      hrefs = html.css("nav a[href]").map { |a| a["href"] }
      expect(hrefs).to include(root_path, series_index_path)
    end

    it "answers a nested path or one with an extension the same way" do
      get "/a/b/c.php"

      expect(response).to have_http_status(:not_found)
      expect(html.at_css("h1").text).to eq(I18n.t("not_found_page.title"))
    end

    it "answers a POST to an unknown path with the same 404" do
      ActionController::Base.allow_forgery_protection = true
      post "/this-page-does-not-exist"

      expect(response).to have_http_status(:not_found)
    ensure
      ActionController::Base.allow_forgery_protection = false
    end

    it "leaves the routes above it alone" do
      get "/up"
      expect(response).to have_http_status(:ok)
    end

    it "leaves turbo-rails' native-app routes to turbo-rails" do
      get "/recede_historical_location"

      expect(response).to have_http_status(:ok)
    end

    it "leaves Active Storage's routes to Active Storage" do
      get "/rails/active_storage/blobs/redirect/bogus/file.mp3"

      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include(I18n.t("not_found_page.title"))
    end
  end

  context "on an unknown host" do
    before { host! "unknown.example" }

    it "still gets the plain 404 page" do
      get "/this-page-does-not-exist"

      expect(response).to have_http_status(:not_found)
      expect(response.body).to eq(Rails.public_path.join("404.html").read)
    end
  end
end
