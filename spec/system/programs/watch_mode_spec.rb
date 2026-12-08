require "rails_helper"

# Watch mode plays the lesson's YouTube video in the site's floating player
# instead of the audio; only one of the two plays at a time.
RSpec.describe "Learner watch mode", type: :system, js: true do
  include ActiveSupport::Testing::TimeHelpers

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:learner) { create(:learner, password: "secret123", password_confirmation: "secret123") }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.new(2025, 11, 8)) }
  let!(:enrollment) { create(:enrollment, learner: learner, cohort: cohort, domain: domain) }
  let!(:video_lesson) { scheduled(position: 1, title: "شرح كتاب التوحيد ١", youtube_url: "https://www.youtube.com/watch?v=rmxvsAEA0Mk") }
  let!(:audio_lesson) { scheduled(position: 2, title: "شرح كتاب التوحيد ٢", youtube_url: nil) }

  def scheduled(position:, title:, youtube_url:)
    lesson = create(:lesson, title: title, youtube_url: youtube_url)
    create(:program_item, :lesson, program: program, position: position, lesson: lesson).tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: Date.new(2025, 11, 8))
    end
  end

  # Stands in for the YouTube embed: echoes each message it gets back to the
  # page, so the spec sees the commands the lesson screen sends.
  FAKE_EMBED = <<~HTML.freeze
    <script>
      window.addEventListener("message", (event) => {
        parent.postMessage(JSON.stringify({ event: "fake-embed-received", data: JSON.parse(event.data) }), "*")
      })
    </script>
  HTML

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
    page.driver.with_playwright_page { |pw| pw.frames.find { _1.url.include?("youtube-nocookie") } }
  end

  def wait_until(message)
    page.document.synchronize { raise Capybara::ExpectationNotMet, message unless yield }
  end

  def video_src = page.evaluate_script("document.querySelector('#floating-video-player iframe').getAttribute('src')")
  def youtube_iframes = page.evaluate_script("document.querySelectorAll('iframe[src*=\"youtube\"]').length")

  def audio_playing?
    page.evaluate_script("(() => { const a = document.querySelector('#audio-player audio'); return !!a && !a.paused })()")
  end

  def start_listening
    click_button I18n.t("programs.today.listen")
    expect(page).to have_css("#lesson_player_controls")
    page.execute_script("document.querySelector('#audio-player audio').play()")
    wait_until("audio did not start") { audio_playing? }
  end

  before do
    travel_to riyadh.local(2025, 11, 9, 10)
    page.driver.with_playwright_page do |pw|
      pw.viewport_size = { width: 360, height: 760 }
      pw.route(%r{^https?://[^/]*(youtube|ytimg)}, lambda do |route, request|
        next route.abort unless request.url.start_with?("https://www.youtube-nocookie.com/embed/")

        route.fulfill(status: 200, contentType: "text/html", body: FAKE_EMBED)
      end)
    end
    visit new_learner_session_path
    fill_in "learner_email", with: learner.email
    fill_in "learner_password", with: "secret123"
    find("form#new_learner [type=submit]").click
    expect(page).to have_no_current_path(new_learner_session_path)
  end

  after { travel_back }

  it "offers the switch only for a lesson with a video" do
    visit learner_cohort_lesson_path(cohort, audio_lesson)
    expect(page).to have_button(I18n.t("programs.today.listen"))
    expect(page).to have_no_field(I18n.t("programs.today.mode_watch"))

    visit learner_cohort_lesson_path(cohort, video_lesson)
    expect(page).to have_field(I18n.t("programs.today.mode_watch"), visible: :all)
  end

  it "shows a thumbnail, loads the nocookie embed only on tap, pauses the audio, and is remembered" do
    visit learner_cohort_lesson_path(cohort, video_lesson)
    start_listening

    choose I18n.t("programs.today.mode_watch"), allow_label_click: true
    expect(page).to have_css("#today_lesson img[src='https://i.ytimg.com/vi/rmxvsAEA0Mk/hqdefault.jpg']")
    expect(page).to have_no_button(I18n.t("programs.today.listen"))
    expect(youtube_iframes).to eq(0)
    expect(audio_playing?).to be(true)

    find("button[aria-label='#{I18n.t("programs.today.watch_label", title: "شرح كتاب التوحيد ١")}']").click

    expect(page).to have_css("#floating-video-player:not(.hidden)")
    wait_until("embed not loaded") { video_src.to_s.start_with?("https://www.youtube-nocookie.com/embed/rmxvsAEA0Mk?") }
    expect(video_src).to include("autoplay=1", "enablejsapi=1")
    wait_until("audio still playing") { !audio_playing? }

    visit learner_cohort_lesson_path(cohort, video_lesson)
    expect(page).to have_checked_field(I18n.t("programs.today.mode_watch"), visible: :all)
    expect(page).to have_css("#today_lesson img[src*='ytimg']")
    expect(page).to have_button(I18n.t("programs.today.watched"))
  end

  it "pauses the video when the audio starts, and the audio when the video plays again" do
    visit learner_cohort_lesson_path(cohort, video_lesson)
    record_embed_messages
    choose I18n.t("programs.today.mode_watch"), allow_label_click: true
    find("button[aria-label='#{I18n.t("programs.today.watch_label", title: "شرح كتاب التوحيد ١")}']").click
    wait_until("embed not listened to") { embed_messages.any? { _1["event"] == "listening" } }

    choose I18n.t("programs.today.mode_listen"), allow_label_click: true
    start_listening
    wait_until("video not paused") { embed_messages.any? { _1["func"] == "pauseVideo" } }

    report_state = ->(message) { embed_frame.evaluate("() => parent.postMessage(JSON.stringify(#{message}), '*')") }
    report_state.call('{ event: "onStateChange", info: 1 }')
    wait_until("audio not paused") { !audio_playing? }

    # A report the embed sent before it handled the pause is not a new start.
    page.execute_script("document.querySelector('#audio-player audio').play()")
    wait_until("audio did not restart") { audio_playing? }
    report_state.call('{ event: "infoDelivery", info: { playerState: 1 } }')
    sleep 0.3
    expect(audio_playing?).to be(true)
  end

  it "pauses the video from any learner page, after the lesson screen is gone" do
    visit learner_cohort_lesson_path(cohort, video_lesson)
    record_embed_messages
    choose I18n.t("programs.today.mode_watch"), allow_label_click: true
    find("button[aria-label='#{I18n.t("programs.today.watch_label", title: "شرح كتاب التوحيد ١")}']").click
    wait_until("embed not listened to") { embed_messages.any? { _1["event"] == "listening" } }

    click_link I18n.t("programs.dashboard.open_cohort")
    expect(page).to have_no_css("#today_lesson")
    find("form[action='#{learner_cohort_play_path(cohort, audio_lesson.id)}'] button").click
    expect(page).to have_css("#lesson_player_controls")

    wait_until("video not paused") { embed_messages.any? { _1["func"] == "pauseVideo" } }
    expect(page).to have_css("#floating-video-player:not(.hidden)")
  end

  it "keeps the video through the matn reader, with the page controls clear of it" do
    matn_book = create(:book, title: "متن كتاب التوحيد").tap do |book|
      book.file.attach(io: File.open(Rails.root.join("spec/files/sample.pdf")), filename: "tawhid.pdf")
      (1..3).each { |number| create(:book_page, book: book, number: number) }
    end
    matn = create(:program_item, :book, program: program, position: 0, book: matn_book)
    create(:cohort_slot, cohort: cohort, program_item: matn, available_on: Date.new(2025, 11, 8))
    video_lesson.update!(matn_item: matn, matn_page: 2)

    visit learner_cohort_lesson_path(cohort, video_lesson)
    start_listening
    choose I18n.t("programs.today.mode_watch"), allow_label_click: true
    find("button[aria-label='#{I18n.t("programs.today.watch_label", title: "شرح كتاب التوحيد ١")}']").click
    wait_until("embed not loaded") { video_src.to_s.include?("youtube-nocookie") }
    page.execute_script("window.__video = document.querySelector('#floating-video-player iframe')")
    src = video_src

    find("#today_matn a", match: :first).click
    expect(page).to have_css("#matn_reader[open]")
    wait_until("reader controls under the video") do
      page.evaluate_script(<<~JS)
        document.querySelector("#matn_reader [data-matn-reader-target='bar']").getBoundingClientRect().bottom <=
          document.getElementById("floating-video-player").getBoundingClientRect().top + 1
      JS
    end
    expect(page.evaluate_script("document.getElementById('floating-video-player').getBoundingClientRect().bottom <= document.getElementById('audio-player-container').getBoundingClientRect().top + 1")).to be(true)

    click_button I18n.t("programs.reader.close")
    expect(page).to have_no_css("#matn_reader[open]")
    expect(page.evaluate_script("document.querySelector('#floating-video-player iframe') === window.__video")).to be(true)
    expect(video_src).to eq(src)
    expect(page).to have_css("#floating-video-player:not(.hidden)")
  end

  it "ticks the lesson as watched with the same completion" do
    visit learner_cohort_lesson_path(cohort, video_lesson)
    choose I18n.t("programs.today.mode_watch"), allow_label_click: true

    click_button I18n.t("programs.today.watched")

    expect(page).to have_text(I18n.t("programs.today.watched_done"))
    expect(enrollment.lesson_completions.pluck(:program_item_id)).to eq([ video_lesson.id ])
  end
end
