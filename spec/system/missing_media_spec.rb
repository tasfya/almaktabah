# frozen_string_literal: true

require "rails_helper"

# A blob row can outlive its object in the bucket. The page still links to the
# object, the browser gets an error back, and the media element must fall back
# instead of showing a broken image or a dead player.
RSpec.describe "Missing media", type: :system, js: true do
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:scholar) { create(:scholar, full_name: "Abdul Aziz") }

  def delete_object(attachment)
    File.delete(ActiveStorage::Blob.service.path_for(attachment.blob.key))
  end

  def image_loaded?(selector)
    page.evaluate_script("(() => { const i = document.querySelector(#{selector.to_json}); return i.complete && i.naturalWidth > 0 })()")
  end

  it "replaces a news image whose object is gone with the placeholder" do
    news = create(:news, scholar: scholar, published_at: 1.day.ago).tap { |n| n.update!(domains: [ domain ]) }
    delete_object(news.thumbnail)

    visit news_path(scholar, news)

    expect(page).to have_css("article img[src*='media-placeholder']")
    expect(image_loaded?("article img")).to be(true)
  end

  it "replaces a domain logo whose object is gone with the site's name, not another site's logo" do
    domain.update!(title: "العلم")
    domain.logo.attach(io: Rails.root.join("spec/files/logo.png").open, filename: "logo.png", content_type: "image/png")
    delete_object(domain.logo)

    news = create(:news, scholar: scholar, published_at: 1.day.ago).tap { |n| n.update!(domains: [ domain ]) }
    visit news_path(scholar, news)

    [ "header[data-controller='navigation']", "footer" ].each do |region|
      within(region) do
        expect(page).to have_css("[data-site-name]", text: "العلم", visible: :visible)
        expect(page).to have_no_css("img", visible: :visible)
      end
    end
    expect(page).to have_no_css("img[src*='/assets/logo']", visible: :all)
  end

  it "keeps a domain logo that loads, with its name hidden" do
    domain.logo.attach(io: Rails.root.join("spec/files/logo.png").open, filename: "logo.png", content_type: "image/png")

    news = create(:news, scholar: scholar, published_at: 1.day.ago).tap { |n| n.update!(domains: [ domain ]) }
    visit news_path(scholar, news)

    expect(page).to have_css("header img[data-site-logo-target='image']", visible: :visible)
    expect(image_loaded?("header img")).to be(true)
    expect(page).to have_no_css("header [data-site-name]", visible: :visible)
  end

  it "removes a lecture video whose object is gone, with its download link, and keeps the audio" do
    lecture = create(:lecture, scholar: scholar).tap { |l| l.update!(domains: [ domain ]) }
    delete_object(lecture.video)

    visit lecture_path(scholar, lecture, kind: lecture.kind_for_url)

    expect(page).to have_no_css("article [data-controller='media-fallback']", visible: :visible)
    expect(page).to have_no_link(I18n.t("buttons.download_video"))
    expect(page).to have_no_text(I18n.t("common.media_unavailable"))
    expect(page).to have_link(I18n.t("buttons.download_audio"))
    expect(page).to have_css("form[data-controller='play-button'] button")
  end

  describe "a lesson video" do
    let(:series) { create(:series, scholar: scholar).tap { |s| s.update!(domains: [ domain ]) } }

    it "is removed with its download link when its object is gone and the lesson has audio" do
      lesson = create(:lesson, :with_video, series: series).tap { |l| l.update!(domains: [ domain ]) }
      delete_object(lesson.video)

      visit series_lesson_path(scholar, series, lesson)

      expect(page).to have_no_css("article video", visible: :visible)
      expect(page).to have_no_link(I18n.t("buttons.download_video"))
      expect(page).to have_no_text(I18n.t("common.media_unavailable"))
      expect(page).to have_link(I18n.t("buttons.download_audio"))
      find("form[data-controller='play-button'] button[data-play-button-target='button']").click
      expect(page).to have_css("#audio-player audio", visible: :all)
    end

    it "keeps a video that loads, with both labelled downloads" do
      lesson = create(:lesson, :with_video, series: series).tap { |l| l.update!(domains: [ domain ]) }

      visit series_lesson_path(scholar, series, lesson)

      expect(page).to have_css("article video", visible: :visible)
      expect(page.evaluate_async_script(<<~JS)).to be(true)
        const done = arguments[0], v = document.querySelector("article video")
        if (v.readyState >= 1) return done(true)
        v.addEventListener("loadedmetadata", () => done(true))
        v.addEventListener("error", () => done(false), true)
      JS
      expect(page).to have_css("article video", visible: :visible)
      expect(page).to have_link(I18n.t("buttons.download_video"))
      expect(page).to have_link(I18n.t("buttons.download_audio"))
    end

    it "is replaced by a notice when its audio object is gone too" do
      lesson = create(:lesson, :with_video, series: series).tap { |l| l.update!(domains: [ domain ]) }
      delete_object(lesson.video)
      delete_object(lesson.audio)

      visit series_lesson_path(scholar, series, lesson)

      expect(page).to have_no_css("article video", visible: :visible)
      expect(page).to have_text(I18n.t("common.media_unavailable"))
    end

    it "is replaced by a notice when its object is gone and the lesson has no audio" do
      lesson = create(:lesson, :with_video, :without_audio, series: series).tap { |l| l.update!(domains: [ domain ]) }
      delete_object(lesson.video)

      visit series_lesson_path(scholar, series, lesson)

      expect(page).to have_no_css("article video", visible: :visible)
      expect(page).to have_text(I18n.t("common.media_unavailable"))
    end
  end

  it "hides an audio player whose object is gone and says it is unavailable" do
    lecture = create(:lecture, scholar: scholar, video: nil).tap { |l| l.update!(domains: [ domain ]) }
    delete_object(lecture.audio)

    visit lecture_path(scholar, lecture, kind: lecture.kind_for_url)
    find("form[data-controller='play-button'] button[data-play-button-target='button']").click

    within("#audio-player") do
      expect(page).to have_text(I18n.t("common.media_unavailable"))
      expect(page).to have_no_css("audio")
    end
  end

  it "shows a notice in the floating player when a lesson video is gone, and recovers for the next video" do
    series = create(:series, title: "Video Series", scholar: scholar).tap { |s| s.update!(domains: [ domain ]) }
    broken = create(:lesson, :with_video, :without_audio, title: "Broken", series: series, position: 1).tap { |l| l.update!(domains: [ domain ]) }
    create(:lesson, :with_video, :without_audio, title: "Working", series: series, position: 2).tap { |l| l.update!(domains: [ domain ]) }
    delete_object(broken.video)

    visit series_path(scholar, series)
    all("[data-controller=video-button]").first.click

    within("#floating-video-player") do
      expect(page).to have_text(I18n.t("common.media_unavailable"))
      expect(page).to have_no_css("video")
    end

    all("[data-controller=video-button]").last.click

    within("#floating-video-player") do
      expect(page).to have_no_text(I18n.t("common.media_unavailable"))
      expect(page).to have_css("video")
    end
  end
end
