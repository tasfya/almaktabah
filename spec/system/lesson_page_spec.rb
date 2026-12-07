# frozen_string_literal: true

require "rails_helper"

# Listening through a series in order: previous/next on the lesson page, the
# current lesson kept and marked in the list, a transcript that does not push
# the list off the page, and the bottom player going on to the next lesson.
RSpec.describe "Lesson page", type: :system, js: true do
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:scholar) { create(:scholar, full_name: "Abdul Aziz") }
  let(:series) { create(:series, title: "Series", scholar: scholar).tap { |s| s.update!(domains: [ domain ]) } }
  let!(:first) { listed(title: "First", position: 1) }
  let!(:second) { listed(title: "Second", position: 2) }
  let!(:third) { listed(title: "Third", position: 3) }

  def listed(**attrs)
    create(:lesson, series: series, **attrs).tap { |l| l.update!(domains: [ domain ]) }
  end

  def phone!
    page.driver.with_playwright_page { |pw| pw.viewport_size = { width: 360, height: 760 } }
  end

  it "links to the previous and next lessons in series order" do
    third.update_column(:position, 0)

    visit series_lesson_path(scholar, series, first)

    expect(page).to have_css("a[rel='prev'][href='#{series_lesson_path(scholar, series, third)}']", text: I18n.t("lessons.show.previous_lesson"))
    find("a[rel='next']", text: I18n.t("lessons.show.next_lesson")).click
    expect(page).to have_css("article h1", text: "Second")
    expect(page).to have_no_css("a[rel='next']")
  end

  it "keeps the current lesson in the list, marked as current" do
    visit series_lesson_path(scholar, series, second)

    expect(page).to have_css("[data-current-lesson] a[aria-current='page']", text: "Second", count: 1)
    expect(page).to have_css("a[aria-current]", count: 1)
    expect(page).to have_link("First")
    expect(page).to have_link("Third")
  end

  it "shows the transcript collapsed in paragraphs, and expands it" do
    segments = Array.new(120) { |i| { start: i * 3, end: i * 3 + 2, text: " جملة من التفريغ رقم #{i}" } }
    second.update!(transcription_json: { text: segments.map { _1[:text] }.join, segments: segments }.to_json)
    phone!

    visit series_lesson_path(scholar, series, second)

    transcript = find("#lesson_transcript")
    expect(transcript).to have_css("p", minimum: 2)
    expect(transcript[:class]).to include("max-h-48")
    expect(transcript.evaluate_script("this.getBoundingClientRect().height")).to be < 250
    expect(page).to have_link("Third")

    button = find("button[aria-controls='lesson_transcript']", text: I18n.t("lessons.show.show_more"))
    button.click
    expect(page).to have_css("button[aria-controls='lesson_transcript'][aria-expanded='true']", text: I18n.t("lessons.show.show_less"))
    expect(transcript.evaluate_script("this.getBoundingClientRect().height")).to be > 250
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to be <= 360
  end

  it "shows a short transcript whole, without a show-more button" do
    second.update!(transcription_json: { text: " جملة قصيرة", segments: [ { start: 0, end: 2, text: " جملة قصيرة" } ] }.to_json)

    visit series_lesson_path(scholar, series, second)

    expect(page).to have_css("#lesson_transcript p", text: "جملة قصيرة")
    expect(page).to have_no_css("button[aria-controls='lesson_transcript']")
  end

  describe "when a lesson ends in the bottom player" do
    def play(lesson)
      visit series_path(scholar, series)
      find("form[action$='/play/lesson/#{lesson.id}'] button").click
      expect(page).to have_css("#audio-player audio#lesson_#{lesson.id}", visible: :all)
    end

    def finish(lesson)
      page.document.synchronize do
        ready = page.evaluate_script("document.querySelector('#lesson_#{lesson.id}').readyState >= 1")
        raise Capybara::ExpectationNotMet, "audio not loaded" unless ready
      end
      page.execute_script("const a = document.querySelector('#lesson_#{lesson.id}'); a.currentTime = a.duration - 0.3; a.play()")
    end

    it "plays the next lesson of the series" do
      play(second)
      finish(second)

      expect(page).to have_css("#audio-player audio#lesson_#{third.id}", visible: :all)
      page.document.synchronize do
        raise Capybara::ExpectationNotMet, "next not playing" if page.evaluate_script("document.querySelector('#lesson_#{third.id}').paused")
      end
    end

    it "stops after the last lesson" do
      play(third)
      finish(third)

      page.document.synchronize do
        raise Capybara::ExpectationNotMet, "not ended" unless page.evaluate_script("document.querySelector('#lesson_#{third.id}').ended")
      end
      expect(page).to have_css("#audio-player audio#lesson_#{third.id}", visible: :all)
    end
  end
end
