# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Lectures", type: :request do
  let!(:domain) { create(:domain, host: "localhost") }
  let!(:scholar) { create(:scholar) }
  let!(:published_lecture) { create(:lecture, published: true, published_at: 1.day.ago, scholar: scholar) }
  let!(:unpublished_lecture) { create(:lecture, published: false, scholar: scholar) }

  before do
    host! "localhost"
    create(:domain_assignment, domain: domain, assignable: published_lecture)
    create(:domain_assignment, domain: domain, assignable: unpublished_lecture)
  end

  def lecture_url_for(lecture)
    lecture_path(scholar, lecture, kind: lecture.kind_for_url)
  end

  describe "GET /lectures" do
    let(:collection_search) { instance_double(TypesenseSearch::CollectionSearchService, call: empty_search_result) }

    before { allow(TypesenseSearch::CollectionSearchService).to receive(:new).and_return(collection_search) }

    it "searches the lecture collection on the request's domain, 15 per page by default" do
      get lectures_path

      expect(TypesenseSearch::CollectionSearchService).to have_received(:new).with(
        collection: "lecture", query: nil, domain_id: domain.id, scholars: nil, topics: [], page: nil, per_page: 15
      )
    end

    it "passes the query, scholar filter and paging params through" do
      get lectures_path, params: { q: " tawhid ", scholars: [ "Scholar A" ], page: "3", per_page: "9" }

      expect(TypesenseSearch::CollectionSearchService).to have_received(:new).with(
        collection: "lecture", query: "tawhid", domain_id: domain.id, scholars: [ "Scholar A" ], topics: [], page: "3", per_page: 9
      )
    end

    it "renders the search page" do
      get lectures_path
      expect(response).to have_http_status(:ok)
      expect(search_page_rendered?).to be(true)
    end

    it "shows the lectures breadcrumb" do
      get lectures_path
      expect(breadcrumb_trail).to eq([ [ I18n.t("breadcrumbs.lectures"), nil ] ])
    end
  end

  describe "GET /:scholar_id/:kind/:id" do
    context "when lecture is published" do
      let!(:same_category) { create(:lecture, category: published_lecture.category, published: true, scholar: scholar) }
      let!(:other_category) { create(:lecture, category: "Other", published: true, scholar: scholar) }

      before do
        [ same_category, other_category ].each do |l|
          create(:domain_assignment, domain: domain, assignable: l)
        end
      end

      it "shows the lecture" do
        get lecture_url_for(published_lecture)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(ERB::Util.html_escape(published_lecture.title))
      end

      it "lists other lectures in the same topic, never itself or another topic" do
        get lecture_url_for(published_lecture)

        related = html.css("[data-more-in-topic] li a").map(&:text)
        expect(related).to include(same_category.title)
        expect(related).not_to include(published_lecture.title, other_category.title)
      end

      it "lists at most 4 related lectures" do
        create_list(:lecture, 6, category: published_lecture.category, published: true, scholar: scholar) do |l|
          create(:domain_assignment, domain: domain, assignable: l)
        end

        get lecture_url_for(published_lecture)
        expect(html.css("[data-more-in-topic] li").size).to eq(4)
      end

      it "shows the lectures index and lecture breadcrumbs" do
        get lecture_url_for(published_lecture)
        expect(breadcrumb_trail).to eq([
          [ I18n.t("breadcrumbs.lectures"), lectures_path ],
          [ published_lecture.title, nil ]
        ])
      end
    end

    context "when the lecture is a written khutbah" do
      let(:pdf_link_selector) { "article a[target='_blank'][href*='/rails/active_storage/']" }
      let!(:written) { create(:lecture, :written, published: true, published_at: 1.day.ago, scholar: scholar) }

      before { create(:domain_assignment, domain: domain, assignable: written) }

      it "links to the text PDF instead of a player" do
        get lecture_url_for(written)

        expect(response).to have_http_status(:ok)
        link = html.at_css(pdf_link_selector)
        expect(link).to be_present
        expect(link.text).to include(I18n.t("lectures.show.text_pdf"))
        expect(link["href"]).to include(written.pdf.blob.filename.to_s)
        expect(html.at_css("article form[action*='/play']")).to be_nil
        expect(html.at_css("article a[download]")).to be_nil
      end

      it "leaves the link out when the PDF object is gone" do
        File.delete(ActiveStorage::Blob.service.path_for(written.pdf.blob.key))

        get lecture_url_for(written)

        expect(response).to have_http_status(:ok)
        expect(html.at_css(pdf_link_selector)).to be_nil
      end
    end

    context "when the lecture has both audio and the text PDF" do
      let!(:both) { create(:lecture, :written, audio: Rack::Test::UploadedFile.new(Rails.root.join("spec/files/audio.mp3"), "audio/mpeg"), published: true, published_at: 1.day.ago, scholar: scholar) }

      before { create(:domain_assignment, domain: domain, assignable: both) }

      it "offers the player, the download and the PDF" do
        get lecture_url_for(both)

        expect(html.at_css("article form[action*='/play']")).to be_present
        expect(html.at_css("article a[download]")).to be_present
        expect(html.at_css("article a[target='_blank'][rel='noopener']").text).to include(I18n.t("lectures.show.text_pdf"))
      end
    end

    context "when the lecture has neither audio nor text" do
      let!(:bare) { create(:lecture, :without_audio, video: nil, published: true, published_at: 1.day.ago, scholar: scholar) }

      before { create(:domain_assignment, domain: domain, assignable: bare) }

      it "still renders, without player or PDF" do
        get lecture_url_for(bare)

        expect(response).to have_http_status(:ok)
        expect(html.at_css("article form[action*='/play']")).to be_nil
        expect(html.at_css("article a[target='_blank'][rel='noopener']")).to be_nil
      end
    end

    context "when the lecture has its written text" do
      let!(:with_text) do
        create(:lecture, :written, content: "<p>فإن الصيام عبادة عظيمة جليلة</p>", published: true, published_at: 1.day.ago, scholar: scholar)
      end

      before { create(:domain_assignment, domain: domain, assignable: with_text) }

      it "shows the text in its own section, next to the PDF button" do
        get lecture_url_for(with_text)

        section = html.at_css("article section#lecture_text")
        expect(section).to be_present
        expect(section.text).to include(I18n.t("lectures.show.text"), "فإن الصيام عبادة عظيمة جليلة")
        expect(section.text).not_to include(I18n.t("common.ai_transcript_disclaimer"))
        expect(html.at_css("article a[target='_blank'][rel='noopener']").text).to include(I18n.t("lectures.show.text_pdf"))
      end
    end

    context "when the written text carries unsafe markup" do
      let!(:unsafe) do
        create(:lecture, :written, content: %(<p onclick="alert(1)">نص</p><script>alert(2)</script><img src=x onerror="alert(3)">), published: true, published_at: 1.day.ago, scholar: scholar)
      end

      before { create(:domain_assignment, domain: domain, assignable: unsafe) }

      it "renders it sanitized" do
        get lecture_url_for(unsafe)

        section = html.at_css("article section#lecture_text")
        expect(section.text).to include("نص")
        expect(section.css("script")).to be_empty
        expect(section.to_html).not_to match(/onclick|onerror/)
      end
    end

    context "when the lecture has no written text" do
      let!(:without_text) { create(:lecture, content: nil, published: true, published_at: 1.day.ago, scholar: scholar) }

      before { create(:domain_assignment, domain: domain, assignable: without_text) }

      it "leaves the text section out" do
        get lecture_url_for(without_text)

        expect(response).to have_http_status(:ok)
        expect(html.at_css("article section#lecture_text")).to be_nil
      end
    end

    it "embeds YouTube only while the media monitor doesn't find the video unavailable" do
      published_lecture.video.purge
      published_lecture.update!(youtube_url: "https://www.youtube.com/watch?v=clHd_J_1pbQ")
      get lecture_url_for(published_lecture)
      expect(response.body).to include("youtube.com/embed/clHd_J_1pbQ")

      published_lecture.update!(youtube_hidden_at: 1.hour.ago)
      get lecture_url_for(published_lecture)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("clHd_J_1pbQ")
    end

    context "when accessed via old scholar slug" do
      it "redirects to canonical URL with 301" do
        old_slug = scholar.slug
        scholar.update!(first_name: "NewUniqueName", last_name: "NewUniqueLast", full_name: "NewUniqueName NewUniqueLast")

        get lecture_path(old_slug, published_lecture.to_param, kind: published_lecture.kind_for_url)
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(lecture_url_for(published_lecture))
      end
    end

    context "when accessed via old lecture slug" do
      it "redirects to canonical URL with 301" do
        old_slug = published_lecture.slug
        published_lecture.update!(title: "New Unique Lecture Title #{SecureRandom.hex(4)}")

        get lecture_path(scholar.to_param, old_slug, kind: published_lecture.kind_for_url)
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(lecture_url_for(published_lecture))
      end
    end

    context "when lecture is unpublished or not found" do
      it "redirects and shows alert for unpublished lecture" do
        get lecture_path(scholar.id, unpublished_lecture.id, kind: unpublished_lecture.kind_for_url)
        expect(response).to be_not_found_page(I18n.t("messages.lecture_not_found"), back_to: lectures_path)
      end

      it "redirects and shows alert for missing lecture" do
        get lecture_path(scholar.id, 999999, kind: I18n.t("activerecord.attributes.lecture.kind.sermon"))
        expect(response).to be_not_found_page(I18n.t("messages.lecture_not_found"), back_to: lectures_path)
      end
    end
  end

  describe "GET /lectures/:id (legacy)" do
    it "redirects to new lecture URL with 301" do
      get "/lectures/#{published_lecture.id}"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to(lecture_path(scholar.slug, published_lecture, kind: published_lecture.kind_for_url))
    end

    it "redirects to lectures index when not found" do
      get "/lectures/999999"
      expect(response).to be_not_found_page(I18n.t("messages.lecture_not_found"), back_to: lectures_path)
    end
  end
end
