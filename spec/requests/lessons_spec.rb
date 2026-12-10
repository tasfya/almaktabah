# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Lessons", type: :request do
  let!(:domain) { create(:domain, host: "localhost") }
  let!(:scholar) { create(:scholar) }
  let!(:series) { create(:series, scholar: scholar, published: true, published_at: 1.day.ago) }
  let!(:published_lesson) { create(:lesson, series: series, published: true, published_at: 1.day.ago) }
  let!(:unpublished_lesson) { create(:lesson, series: series, published: false) }

  before do
    host! "localhost"
    create(:domain_assignment, domain: domain, assignable: series)
    create(:domain_assignment, domain: domain, assignable: published_lesson)
    create(:domain_assignment, domain: domain, assignable: unpublished_lesson)
  end

  def related_lesson_links
    section = html.css("section").find { |s| s.at_css("h2")&.text&.strip == I18n.t("common.related_content") }
    return [] unless section

    lesson_prefix = "#{series_path(scholar, series)}/"
    section.css("a[href]").map { |a| a["href"] }.select { |href| href.start_with?(lesson_prefix) }.uniq
  end

  describe "GET /:scholar_id/series/:series_id/lessons/:id" do
    context "when lesson is published" do
      let!(:other_lesson) { create(:lesson, series: series, published: true, published_at: 2.days.ago) }

      before do
        create(:domain_assignment, domain: domain, assignable: other_lesson)
      end

      it "shows the lesson" do
        get series_lesson_path(scholar, series, published_lesson)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(ERB::Util.html_escape(published_lesson.title))
      end

      it "embeds the YouTube player for a link stored in /embed/ form" do
        published_lesson.update!(youtube_url: "https://www.youtube.com/embed/clHd_J_1pbQ")

        get series_lesson_path(scholar, series, published_lesson)
        iframe = Nokogiri::HTML(response.body).at_css("iframe[data-controller='youtube-embed']")
        expect(iframe["src"]).to start_with("https://www.youtube.com/embed/clHd_J_1pbQ?")
      end

      it "leaves out the YouTube player while the media monitor finds the video unavailable" do
        published_lesson.update!(youtube_url: "https://www.youtube.com/embed/clHd_J_1pbQ", youtube_hidden_at: 1.hour.ago)

        get series_lesson_path(scholar, series, published_lesson)
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("clHd_J_1pbQ")
      end

      it "lists the lessons of the same series, the current one included" do
        get series_lesson_path(scholar, series, published_lesson)
        expect(related_lesson_links).to include(series_lesson_path(scholar, series, other_lesson))
        expect(related_lesson_links).to include(series_lesson_path(scholar, series, published_lesson))
      end

      it "lists every published lesson in the series" do
        more_lessons = create_list(:lesson, 6, series: series, published: true, published_at: 1.day.ago) do |l|
          create(:domain_assignment, domain: domain, assignable: l)
        end

        get series_lesson_path(scholar, series, published_lesson)
        expected = [ published_lesson, other_lesson, *more_lessons ].map { |l| series_lesson_path(scholar, series, l) }
        expect(related_lesson_links).to match_array(expected)
      end

      it "shows the series index, series and lesson breadcrumbs" do
        get series_lesson_path(scholar, series, published_lesson)
        expect(breadcrumb_trail).to eq([
          [ I18n.t("breadcrumbs.series"), series_index_path ],
          [ series.title, series_path(scholar, series) ],
          [ published_lesson.title, nil ]
        ])
      end

      it "runs the same number of queries and renders one share dialog however many lessons the series has" do
        add_one_lesson_per_media_kind = lambda do
          [ [], [ :with_final_audio ], [ :without_audio, :with_video ], [ :without_audio ] ].each do |traits|
            lesson = create(:lesson, *traits, series: series, published: true, published_at: 1.day.ago)
            create(:domain_assignment, domain: domain, assignable: lesson)
          end
        end
        visit_lesson = -> { count_queries { get series_lesson_path(scholar, series, published_lesson) } }

        add_one_lesson_per_media_kind.call
        visit_lesson.call
        few = visit_lesson.call
        dialogs = response.body.scan("<dialog").size
        3.times { add_one_lesson_per_media_kind.call }

        expect(visit_lesson.call).to eq(few)
        expect(response.body.scan("<dialog").size).to eq(dialogs)
      end
    end

    context "when accessed via old scholar slug" do
      it "redirects to canonical URL with 301" do
        old_slug = scholar.slug
        scholar.update!(first_name: "NewUniqueName", last_name: "NewUniqueLast", full_name: "NewUniqueName NewUniqueLast")

        get series_lesson_path(old_slug, series.to_param, published_lesson.id)
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(series_lesson_path(scholar, series, published_lesson))
      end
    end

    context "when lesson is unpublished or not found" do
      it "redirects for unpublished lesson" do
        get series_lesson_path(scholar.to_param, series.to_param, unpublished_lesson.id)
        expect(response).to be_not_found_page(I18n.t("messages.lesson_not_found"), back_to: series_index_path)
      end

      it "sends a lesson that moved to another scholar's series to its new URL with 301" do
        other_scholar = create(:scholar)
        new_series = create(:series, scholar: other_scholar, published: true, published_at: 1.day.ago)
        create(:domain_assignment, domain: domain, assignable: new_series)
        published_lesson.update!(series: new_series)

        get series_lesson_path(scholar.to_param, series.to_param, published_lesson.id)
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(series_lesson_path(other_scholar, new_series, published_lesson))
      end

      it "sends a moved lesson that left this site to its new URL on its canonical site with 301" do
        hub = create(:domain, host: "hub.example.test", name: Domain::ILM_NAME)
        other_scholar = create(:scholar)
        new_series = create(:series, :without_domain, scholar: other_scholar, published: true, published_at: 1.day.ago)
        create(:domain_assignment, domain: hub, assignable: new_series)
        published_lesson.update!(series: new_series)
        published_lesson.domain_assignments.destroy_all
        create(:domain_assignment, domain: hub, assignable: published_lesson)

        get series_lesson_path(scholar.to_param, series.to_param, published_lesson.id)
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to("http://hub.example.test#{series_lesson_path(other_scholar, new_series, published_lesson)}")
      end

      it "keeps the not-found page when the moved lesson's new series is not on this site" do
        new_series = create(:series, :without_domain, published: true, published_at: 1.day.ago)
        published_lesson.update!(series: new_series)

        get series_lesson_path(scholar.to_param, series.to_param, published_lesson.id)
        expect(response).to be_not_found_page(I18n.t("messages.lesson_not_found"), back_to: series_index_path)
      end

      it "sends an unpublished copy of another lesson's recording to that lesson with 301" do
        unpublished_lesson.update!(duplicate_of: published_lesson)

        get series_lesson_path(scholar.to_param, series.to_param, unpublished_lesson.id)
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to(series_lesson_path(scholar, series, published_lesson))
      end

      it "keeps the not-found page for a copy whose original is no longer published" do
        unpublished_lesson.update!(duplicate_of: published_lesson)
        published_lesson.update!(published: false)

        get series_lesson_path(scholar.to_param, series.to_param, unpublished_lesson.id)
        expect(response).to be_not_found_page(I18n.t("messages.lesson_not_found"), back_to: series_index_path)
      end

      it "shows a published lesson even if it records an original" do
        published_lesson.update!(duplicate_of: create(:lesson, series: series, published: true, published_at: 1.day.ago))

        get series_lesson_path(scholar, series, published_lesson)
        expect(response).to have_http_status(:ok)
      end

      it "redirects for missing lesson" do
        get series_lesson_path(scholar.to_param, series.to_param, 999999)
        expect(response).to be_not_found_page(I18n.t("messages.lesson_not_found"), back_to: series_index_path)
      end
    end
  end

  describe "legacy lesson URLs" do
    let(:legacy_lessons_path) { "/#{ERB::Util.url_encode('الدروس')}" }

    it "redirects the legacy lessons index to the series index with 301" do
      get legacy_lessons_path
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to(series_index_path)
    end

    it "redirects a legacy lesson to the nested lesson URL with 301" do
      get "#{legacy_lessons_path}/#{published_lesson.id}"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to(series_lesson_path(scholar, series, published_lesson))
    end

    it "redirects to series index when lesson not found" do
      get "#{legacy_lessons_path}/999999"
      expect(response).to be_not_found_page(I18n.t("messages.lesson_not_found"), back_to: series_index_path)
    end
  end
end
