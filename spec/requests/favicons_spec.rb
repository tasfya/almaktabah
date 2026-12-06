# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Site favicons", type: :request do
  let!(:domain) { create(:domain, host: "localhost") }

  before { host! "localhost" }

  def attach(name, file, content_type)
    domain.public_send(name).attach(io: File.open(Rails.root.join("spec/files", file)), filename: file, content_type: content_type)
  end

  describe "GET /favicon.svg" do
    context "when the site has an SVG favicon" do
      before { attach(:favicon_svg, "icon.svg", "image/svg+xml") }

      it "serves it inline as an SVG image" do
        get "/favicon.svg", params: { v: domain.favicon_svg.blob.id }

        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("image/svg+xml")
        expect(response.headers["Content-Disposition"]).to start_with("inline")
        expect(response.body).to eq(File.read(Rails.root.join("spec/files/icon.svg")))
      end

      it "locks the document down so an SVG cannot run script" do
        get "/favicon.svg", params: { v: domain.favicon_svg.blob.id }

        expect(response.headers["Content-Security-Policy"]).to eq("default-src 'none'; style-src 'unsafe-inline'; sandbox")
        expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
      end

      it "is cacheable by the CDN and sets no cookie" do
        get "/favicon.svg", params: { v: domain.favicon_svg.blob.id }

        expect(response.headers["Cache-Control"]).to eq("max-age=31556952, public")
        expect(response.headers["Set-Cookie"]).to be_blank
      end
    end

    it "redirects a missing or stale version to the current one, with a short cache" do
      attach(:favicon_svg, "icon.svg", "image/svg+xml")

      get "/favicon.svg", params: { v: domain.favicon_svg.blob.id + 1 }

      expect(response).to redirect_to("/favicon.svg?v=#{domain.favicon_svg.blob.id}")
      expect(response.headers["Cache-Control"]).to eq("max-age=300, public")
    end

    it "serves only the requesting site's favicon" do
      other = create(:domain, host: "other.example")
      other.favicon_svg.attach(io: File.open(Rails.root.join("spec/files/icon.svg")), filename: "icon.svg", content_type: "image/svg+xml")

      get "/favicon.svg", params: { v: other.favicon_svg.blob.id }

      expect(response).to have_http_status(:not_found)
    end

    it "is not found when the site has no SVG favicon" do
      get "/favicon.svg"

      expect(response).to have_http_status(:not_found)
    end

    it "is not found when the attachment is not an SVG" do
      attach(:favicon_svg, "icon.png", "image/png")

      get "/favicon.svg", params: { v: domain.favicon_svg.blob.id }

      expect(response).to have_http_status(:not_found)
    end

    it "is not found when the stored file is gone" do
      attach(:favicon_svg, "icon.svg", "image/svg+xml")
      domain.favicon_svg.blob.service.delete(domain.favicon_svg.blob.key)

      get "/favicon.svg", params: { v: domain.favicon_svg.blob.id }

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "icon links in the page head" do
    def icon_links
      get about_path
      Nokogiri::HTML(response.body).css('link[rel="icon"], link[rel="apple-touch-icon"]')
    end

    it "renders no icon link when the site has no icons" do
      expect(icon_links).to be_empty
    end

    context "when the site has every icon" do
      before do
        attach(:favicon_ico, "favicon.ico", "image/x-icon")
        attach(:favicon_png, "icon.png", "image/png")
        attach(:favicon_svg, "icon.svg", "image/svg+xml")
        attach(:apple_touch_icon, "apple-touch-icon.png", "image/png")
      end

      it "links the SVG through the app endpoint and keeps the ico and png fallbacks" do
        links = icon_links

        expect(links.map { _1["href"] }).to all(be_present)
        expect(links.map { _1["type"] }).to include("image/svg+xml", "image/x-icon", "image/png")
        expect(links.find { _1["type"] == "image/svg+xml" }["href"]).to eq("/favicon.svg?v=#{domain.favicon_svg.blob.id}")
      end
    end
  end
end
