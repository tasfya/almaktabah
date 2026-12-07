# frozen_string_literal: true

require "rails_helper"

# The bottom player is turbo-permanent, so a lesson started from a list keeps
# playing while the visitor opens its page. The page must then drive that
# player instead of starting a second copy of the same lesson.
RSpec.describe "One player per lesson", type: :system, js: true do
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:scholar) { create(:scholar, full_name: "Abdul Aziz") }
  let(:series) { create(:series, title: "Series", scholar: scholar).tap { |s| s.update!(domains: [ domain ]) } }
  let(:long_audio) { Rack::Test::UploadedFile.new(Rails.root.join("spec/files/long_audio.mp3"), "audio/mpeg") }
  let(:long_video) { Rack::Test::UploadedFile.new(Rails.root.join("spec/files/long_video.mp4"), "video/mp4") }

  def playing
    page.evaluate_script("[...document.querySelectorAll('audio, video')].filter(m => !m.paused).map(m => m.tagName)")
  end

  def media_time(selector)
    page.evaluate_script("document.querySelector(#{selector.to_json}).currentTime")
  end

  def eventually(message)
    page.document.synchronize { raise Capybara::ExpectationNotMet, message unless yield }
  end

  def start_from_list(lesson)
    visit series_path(scholar, series)
    find("form[action$='/play/lesson/#{lesson.id}'] button").click
    eventually("bottom player not playing") { playing == [ "AUDIO" ] }
  end

  def open_page_of(lesson)
    find("a[href='#{series_lesson_path(scholar, series, lesson)}']", match: :first).click
    expect(page).to have_css("article h1", text: lesson.title)
  end

  it "makes the lesson page's play button control the bottom player" do
    lesson = create(:lesson, title: "Audio lesson", series: series, position: 1, audio: long_audio).tap { |l| l.update!(domains: [ domain ]) }

    start_from_list(lesson)
    open_page_of(lesson)

    expect(playing).to eq([ "AUDIO" ])
    button = "article form[data-controller='play-button']"
    expect(page).to have_css("#{button} [data-play-button-target='pauseIcon']:not(.hidden)", visible: :all)

    find("#{button} button").click
    eventually("audio still playing") { playing.empty? }
    expect(page).to have_css("#{button} [data-play-button-target='playIcon']:not(.hidden)", visible: :all)

    find("#{button} button").click
    eventually("audio not resumed") { playing == [ "AUDIO" ] }
    expect(page).to have_css("#audio-player audio#lesson_#{lesson.id}", visible: :all, count: 1)
  end

  it "hands the position between the bottom player and the page video, and back when the visitor leaves" do
    lesson = create(:lesson, title: "Video lesson", series: series, position: 1, audio: long_audio, video: long_video).tap { |l| l.update!(domains: [ domain ]) }
    audio = "#audio-player audio#lesson_#{lesson.id}"

    start_from_list(lesson)
    page.execute_script("document.querySelector(#{audio.to_json}).currentTime = 20")
    open_page_of(lesson)
    expect(playing).to eq([ "AUDIO" ])

    page.execute_script("document.querySelector('article video').play()")
    eventually("video did not take over") { playing == [ "VIDEO" ] }
    expect(media_time("article video")).to be >= 20

    page.execute_script("document.querySelector('article video').currentTime = 40")
    find("article header a[href='#{series_path(scholar, series)}']").click
    expect(page).to have_no_css("article video")

    eventually("bottom player did not take back") { playing == [ "AUDIO" ] }
    expect(media_time(audio)).to be >= 40
  end

  describe "a lesson with a video" do
    let!(:lesson) { create(:lesson, title: "Video lesson", series: series, position: 1, audio: long_audio, video: long_video).tap { |l| l.update!(domains: [ domain ]) } }
    let(:audio) { "#audio-player audio#lesson_#{lesson.id}" }

    before do
      start_from_list(lesson)
      page.execute_script("document.querySelector(#{audio.to_json}).currentTime = 20")
      open_page_of(lesson)
    end

    it "keeps the video where the visitor moved it before pressing play" do
      page.execute_script("const v = document.querySelector('article video'); v.currentTime = 45; v.play()")
      eventually("video did not take over") { playing == [ "VIDEO" ] }

      expect(media_time("article video")).to be >= 45
    end

    it "hands a paused video's position back to the bottom player, still paused" do
      page.execute_script("document.querySelector('article video').play()")
      eventually("video did not take over") { playing == [ "VIDEO" ] }
      page.execute_script("const v = document.querySelector('article video'); v.pause(); v.currentTime = 40")

      find("article header a[href='#{series_path(scholar, series)}']").click
      expect(page).to have_no_css("article video")

      eventually("position not handed back") { media_time(audio) >= 40 }
      expect(playing).to be_empty
    end
  end

  it "keeps a paused bottom player paused across a visit" do
    lesson = create(:lesson, title: "Audio lesson", series: series, position: 1, audio: long_audio).tap { |l| l.update!(domains: [ domain ]) }

    start_from_list(lesson)
    eventually("audio not progressing") { media_time("#audio-player audio") > 1 }
    page.execute_script("document.querySelector('#audio-player audio').pause()")
    open_page_of(lesson)

    expect(page).to have_css("article form[data-controller='play-button'] [data-play-button-target='playIcon']:not(.hidden)", visible: :all)
    expect(playing).to be_empty
  end
end
