# frozen_string_literal: true

require "rails_helper"

# A lesson or lecture with a YouTube link and no video file embeds the video on
# its page; that embed and the bottom audio player pause each other.
RSpec.describe "Inline YouTube embed", type: :system, js: true do
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:scholar) { create(:scholar) }
  let(:series) { create(:series, scholar: scholar).tap { |s| s.update!(domains: [ domain ]) } }
  let(:youtube_url) { "https://www.youtube.com/watch?v=rmxvsAEA0Mk" }

  # Stands in for the YouTube embed: echoes each message it gets back to the
  # page, so the spec sees the commands the page sends.
  FAKE_PAGE_EMBED = <<~HTML.freeze
    <script>
      window.addEventListener("message", (event) => {
        parent.postMessage(JSON.stringify({ event: "fake-embed-received", data: JSON.parse(event.data) }), "*")
      })
    </script>
  HTML

  before do
    page.driver.with_playwright_page do |pw|
      pw.viewport_size = { width: 360, height: 760 }
      pw.route(%r{^https?://[^/]*(youtube|ytimg)}, lambda do |route, request|
        next route.abort unless request.url.start_with?("https://www.youtube.com/embed/")

        route.fulfill(status: 200, contentType: "text/html", body: FAKE_PAGE_EMBED)
      end)
    end
  end

  def record_embed_messages
    page.execute_script(<<~JS)
      window.__embedMessages = []
      window.addEventListener("message", (event) => {
        try {
          const message = JSON.parse(event.data)
          if (message.event === "fake-embed-received") window.__embedMessages.push(message.data)
        } catch {}
      })
    JS
  end

  def embed_messages = page.evaluate_script("window.__embedMessages")

  def embed_frame
    page.driver.with_playwright_page { |pw| pw.frames.find { _1.url.start_with?("https://www.youtube.com/embed/") } }
  end

  def report_state(message)
    embed_frame.evaluate("() => parent.postMessage(JSON.stringify(#{message}), '*')")
  end

  def wait_until(message)
    page.document.synchronize { raise Capybara::ExpectationNotMet, message unless yield }
  end

  def audio_playing?
    page.evaluate_script("(() => { const a = document.querySelector('#audio-player audio'); return !!a && !a.paused })()")
  end

  def start_audio
    find("article form[data-controller='play-button'] button[data-play-button-target='button']").click
    expect(page).to have_css("#audio-player audio", visible: :all)
    page.execute_script("document.querySelector('#audio-player audio').play()")
    wait_until("audio did not start") { audio_playing? }
  end

  shared_examples "an embed that takes turns with the audio" do
    it "embeds the video with its JS API on, pauses it when the audio starts, and pauses the audio when it plays" do
      visit path
      record_embed_messages
      src = find("article iframe[data-controller='youtube-embed']")["src"]
      expect(src).to start_with("https://www.youtube.com/embed/rmxvsAEA0Mk?")
      expect(src).to include("enablejsapi=1", "origin=#{CGI.escape(page.evaluate_script('location.origin'))}")
      wait_until("embed not listened to") { embed_messages.any? { _1["event"] == "listening" } }

      start_audio
      wait_until("video not paused") { embed_messages.any? { _1["func"] == "pauseVideo" } }

      report_state('{ event: "onStateChange", info: 1 }')
      wait_until("audio not paused") { !audio_playing? }

      # A report the embed sent before it handled the pause is not a new start.
      page.execute_script("document.querySelector('#audio-player audio').play()")
      wait_until("audio did not restart") { audio_playing? }
      report_state('{ event: "infoDelivery", info: { playerState: 1 } }')
      sleep 0.3
      expect(audio_playing?).to be(true)
    end
  end

  context "on a lesson page" do
    let(:record) { create(:lesson, series: series, youtube_url: youtube_url).tap { |l| l.update!(domains: [ domain ]) } }
    let(:path) { series_lesson_path(scholar, series, record) }

    it_behaves_like "an embed that takes turns with the audio"
  end

  context "on a lecture page" do
    let(:record) { create(:lecture, scholar: scholar, video: nil, youtube_url: youtube_url).tap { |l| l.update!(domains: [ domain ]) } }
    let(:path) { lecture_path(scholar, record, kind: record.kind_for_url) }

    it_behaves_like "an embed that takes turns with the audio"
  end
end
