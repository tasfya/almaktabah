# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Series", type: :request do
  let!(:domain) { create(:domain, host: "localhost") }
  let!(:scholar) { create(:scholar) }
  let!(:published_series) { create(:series, scholar: scholar, published: true, published_at: 1.day.ago) }

  before do
    host! "localhost"
    create(:domain_assignment, domain: domain, assignable: published_series)
  end

  describe "GET /:scholar_id/series/:id" do
    it "says lessons are coming soon, links back to the series list and is not indexed while the series has no lesson" do
      get series_path(scholar, published_series)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("series.show.lessons_coming_soon"))
      expect(response.body).to include(%(href="#{series_index_path}"))
      expect(response.body).to match(/<meta name="robots" content="[^"]*noindex/)
    end

    it "lists lessons without the coming-soon note once one is published here" do
      lesson = create(:lesson, series: published_series, published: true, published_at: 1.day.ago)
      create(:domain_assignment, domain: domain, assignable: lesson)

      get series_path(scholar, published_series)

      expect(response.body).not_to include(I18n.t("series.show.lessons_coming_soon"))
      expect(response.body).not_to match(/<meta name="robots" content="[^"]*noindex/)
    end

    it "shows the series" do
      get series_path(scholar, published_series)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(ERB::Util.html_escape(published_series.title))
    end

    it "runs the same number of queries and renders one share dialog however many lessons the series has" do
      add_one_lesson_per_media_kind = lambda do
        [ [], [ :with_final_audio ], [ :without_audio, :with_video ], [ :without_audio ] ].each do |traits|
          lesson = create(:lesson, *traits, series: published_series, published: true, published_at: 1.day.ago)
          create(:domain_assignment, domain: domain, assignable: lesson)
        end
      end
      visit_series = -> { count_queries { get series_path(scholar, published_series) } }

      add_one_lesson_per_media_kind.call
      visit_series.call
      few = visit_series.call
      dialogs = response.body.scan("<dialog").size
      3.times { add_one_lesson_per_media_kind.call }

      expect(visit_series.call).to eq(few)
      expect(response.body.scan("<dialog").size).to eq(dialogs)
    end

    context "when the series has the explained book's PDF" do
      before { published_series.explainable.attach(io: File.open(Rails.root.join("spec/files/sample.pdf")), filename: "matn.pdf", content_type: "application/pdf") }

      it "links to the PDF with its label" do
        get series_path(scholar, published_series)

        link = html.at_css("article a[target='_blank'][href*='/rails/active_storage/']")
        expect(link).to be_present
        expect(link.text).to include(I18n.t("series.show.explainable_pdf"))
      end

      it "leaves the link out when the PDF object is gone" do
        File.delete(ActiveStorage::Blob.service.path_for(published_series.explainable.blob.key))

        get series_path(scholar, published_series)

        expect(response).to have_http_status(:ok)
        expect(html.at_css("article a[href*='/rails/active_storage/']")).to be_nil
      end
    end

    context "when the series has no PDF" do
      it "renders no PDF link" do
        get series_path(scholar, published_series)

        expect(response).to have_http_status(:ok)
        expect(html.at_css("article a[href*='/rails/active_storage/']")).to be_nil
      end
    end

    context "when accessed via old scholar slug" do
      it "redirects to canonical URL with 301" do
        old_slug = scholar.slug
        scholar.update!(first_name: "NewUniqueName", last_name: "NewUniqueLast", full_name: "NewUniqueName NewUniqueLast")

        get series_path(old_slug, published_series.to_param)
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(series_path(scholar, published_series))
      end
    end

    context "when accessed via old series slug" do
      it "redirects to canonical URL with 301" do
        old_slug = published_series.slug
        published_series.update!(title: "New Unique Series Title #{SecureRandom.hex(4)}")

        get series_path(scholar.to_param, old_slug)
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(series_path(scholar, published_series))
      end
    end

    context "when series is not found" do
      it "redirects to series index" do
        get series_path(scholar.id, 999999)
        expect(response).to be_not_found_page(I18n.t("messages.series_not_found"), back_to: series_index_path)
      end
    end
  end

  describe "lesson pagination" do
    before { stub_const("Series::LESSONS_PER_PAGE", 3) }

    # Positions 1..5, a tie at 3, and two lessons without a position, which
    # list last: eight lessons over three pages. Ties and missing positions are
    # legacy data the validations now refuse, so they are written directly.
    let!(:lessons) do
      [ 1, 2, 3, 3, 4, 5, nil, nil ].map do |position|
        create(:lesson, series: published_series, published: true, published_at: 1.day.ago).tap { _1.update_column(:position, position) }
      end
    end

    def listed_lesson_paths
      prefix = "#{series_path(scholar, published_series)}/"
      html.css("h3").filter_map { |h3| h3.ancestors("a").first&.[]("href") }.select { |href| href.start_with?(prefix) }
    end

    def pagination_hrefs = html.css("nav[aria-label='Pagination'] a").map { |a| a["href"] }

    it "lists every lesson exactly once across the pages, in lesson order" do
      listed = (1..3).flat_map do |page|
        get series_path(scholar, published_series, page: page)
        listed_lesson_paths
      end

      expect(listed).to eq(lessons.map { |lesson| series_lesson_path(scholar, published_series, lesson) })
    end

    it "links the other pages" do
      get series_path(scholar, published_series, page: 2)

      expect(pagination_hrefs).to include(series_path(scholar, published_series), series_path(scholar, published_series, page: 3))
    end

    it "marks skipped page numbers with an ellipsis" do
      stub_const("Series::LESSONS_PER_PAGE", 1)

      get series_path(scholar, published_series)

      nav = html.at_css("nav[aria-label='Pagination']").text
      expect(nav).to include("…")
      expect(nav).not_to include("gap")
    end

    it "shows the current page number, unlinked" do
      get series_path(scholar, published_series, page: 2)

      expect(html.at_css("nav[aria-label='Pagination'] [aria-current='page']")&.text&.strip).to eq("2")
    end

    it "shows the page number out of the number of pages" do
      get series_path(scholar, published_series, page: 2)

      expect(response.body).to include(I18n.t("common.pagination_page_of", page: 2, pages: 3))
    end

    it "numbers the lessons from the start of the series" do
      get series_path(scholar, published_series, page: 2)

      expect(html.css("[data-lesson-index]").map { |span| span.text.strip }).to eq(%w[4 5 6])
    end

    it "gives later pages their own canonical URL and title" do
      get series_path(scholar, published_series, page: 2)

      expect(response).to have_canonical("http://localhost#{series_path(scholar, published_series)}?page=2")
      expect(html.at_css("title").text).to start_with(I18n.t("series.show.page_title", page: 2, title: ""))
    end

    it "shows the first page for a page number that is not a positive number" do
      %w[0 -1 abc].each do |page|
        get series_path(scholar, published_series, page: page)

        expect(response).to have_http_status(:ok)
        expect(listed_lesson_paths.first).to eq(series_lesson_path(scholar, published_series, lessons.first))
      end
    end

    it "advertises no page URLs in the Link header" do
      get series_path(scholar, published_series, page: 2)
      expect(response.headers["Link"].to_s).not_to include("page=")

      get series_lesson_path(scholar, published_series, lessons[4])
      expect(response.headers["Link"].to_s).not_to include("page=")
    end

    it "keeps the series URL as the canonical URL of the first page" do
      get series_path(scholar, published_series)

      expect(response).to have_canonical("http://localhost#{series_path(scholar, published_series)}")
    end

    describe "on a lesson page" do
      it "lists the lessons of the page the lesson falls on, itself included, and links the series pages" do
        lesson = lessons[4]

        get series_lesson_path(scholar, published_series, lesson)

        expect(listed_lesson_paths).to eq(lessons[3..5].map { |l| series_lesson_path(scholar, published_series, l) })
        expect(html.css("[data-lesson-index]").map { |span| span.text.strip }).to eq(%w[4 5 6])
        expect(pagination_hrefs).to include(series_path(scholar, published_series), series_path(scholar, published_series, page: 3))
        expect(pagination_hrefs).to all(satisfy { |href| !href.start_with?(series_lesson_path(scholar, published_series, lesson)) })
      end

      it "finds the page of a lesson without a position" do
        get series_lesson_path(scholar, published_series, lessons.last)

        expect(listed_lesson_paths).to eq([ lessons[6], lessons.last ].map { |l| series_lesson_path(scholar, published_series, l) })
      end
    end
  end

  describe "GET /series/:id (legacy)" do
    it "redirects to new series URL with 301" do
      get "/series/#{published_series.id}"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to(series_path(scholar.slug, published_series))
    end

    it "redirects to series index when not found" do
      get "/series/999999"
      expect(response).to be_not_found_page(I18n.t("messages.series_not_found"), back_to: series_index_path)
    end
  end
end
