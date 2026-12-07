require "rails_helper"

# The matn reader opens over the lesson screen, so the site's audio player
# keeps playing underneath it and browser back only closes it.
RSpec.describe "Learner matn reader", type: :system, js: true do
  include ActiveSupport::Testing::TimeHelpers

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:learner) { create(:learner, password: "secret123", password_confirmation: "secret123") }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.new(2025, 11, 8)) }
  let!(:enrollment) { create(:enrollment, learner: learner, cohort: cohort, domain: domain) }
  let(:matn_book) do
    create(:book, title: "متن كتاب التوحيد").tap do |book|
      book.file.attach(io: File.open(Rails.root.join("spec/files/sample.pdf")), filename: "tawhid.pdf")
    end
  end
  let!(:book_pages) { (1..5).map { |number| create(:book_page, book: matn_book, number: number) } }
  let!(:matn) { scheduled(:book, position: 1, book: matn_book) }
  let!(:paged_lesson) { scheduled(:lesson, position: 2, matn_item: matn, matn_page: 3, title_override: "شرح كتاب التوحيد ١") }
  let!(:unpaged_lesson) { scheduled(:lesson, position: 3, matn_item: matn, title_override: "شرح كتاب التوحيد ٢") }

  def scheduled(kind, position:, **attributes)
    create(:program_item, kind, program: program, position: position, **attributes).tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: Date.new(2025, 11, 8))
    end
  end

  def wait_until(message)
    page.document.synchronize { raise Capybara::ExpectationNotMet, message unless yield }
  end

  def audio_playing?
    page.evaluate_script("(() => { const a = document.querySelector('#audio-player audio'); return !!a && !a.paused })()")
  end

  def reader_image_shows?(number)
    page.evaluate_script("document.querySelector('#matn_reader img').getAttribute('src')")
        .include?(book_pages[number - 1].image.blob.signed_id)
  end

  def start_listening(item)
    visit learner_cohort_lesson_path(cohort, item)
    click_button I18n.t("programs.today.listen")
    expect(page).to have_css("#lesson_player_controls")
    page.execute_script("document.querySelector('#audio-player audio').play()")
    wait_until("audio did not start") { audio_playing? }
    page.execute_script("window.__audio = document.querySelector('#audio-player audio'); window.__screen = document.querySelector('#today_screen')")
  end

  # A Turbo restore visit would re-fetch and re-render the lesson screen.
  def track_turbo_visits
    page.execute_script("window.__visits = []; document.addEventListener('turbo:visit', (e) => window.__visits.push(e.detail.action))")
  end

  def turbo_visits = page.evaluate_script("window.__visits")

  def open_reader
    find("#today_matn a", match: :first).click
    expect(page).to have_css("#matn_reader[open]")
  end

  def fetched_pages
    page.evaluate_script(<<~JS)
      (() => {
        const fetched = performance.getEntriesByType("resource").map((entry) => entry.name)
        const pages = JSON.parse(document.querySelector("[data-controller~='matn-reader']").dataset.matnReaderPagesValue)
        return pages.map((url, index) => fetched.some((name) => name.endsWith(url)) ? index + 1 : null).filter(Boolean)
      })()
    JS
  end

  before do
    travel_to riyadh.local(2025, 11, 9, 10)
    page.driver.with_playwright_page { |pw| pw.viewport_size = { width: 360, height: 760 } }
    visit new_learner_session_path
    fill_in "learner_email", with: learner.email
    fill_in "learner_password", with: "secret123"
    find("form#new_learner [type=submit]").click
    expect(page).to have_no_current_path(new_learner_session_path)
  end

  after { travel_back }

  it "opens at the lesson's page, pages through, returns to it, and back closes it while the audio plays on" do
    start_listening(paged_lesson)
    track_turbo_visits
    open_reader

    within("#matn_reader") do
      expect(page).to have_text("ص 3 / 5")
      expect(reader_image_shows?(3)).to be(true)
      wait_until("neighbours not preloaded") { fetched_pages == [ 2, 3, 4 ] }

      click_button I18n.t("programs.reader.next")
      expect(page).to have_text("ص 4 / 5")
      expect(reader_image_shows?(4)).to be(true)
      click_button I18n.t("programs.reader.previous")
      click_button I18n.t("programs.reader.previous")
      expect(page).to have_text("ص 2 / 5")
      click_button I18n.t("programs.reader.back_to_lesson")
      expect(page).to have_text("ص 3 / 5")
    end

    page.go_back

    expect(page).to have_no_css("#matn_reader[open]")
    expect(page).to have_current_path(learner_cohort_lesson_path(cohort, paged_lesson))
    expect(page.evaluate_script("document.querySelector('#audio-player audio') === window.__audio")).to be(true)
    expect(page.evaluate_script("document.querySelector('#today_screen') === window.__screen")).to be(true)
    expect(audio_playing?).to be(true)
    expect(turbo_visits).to be_empty

    page.go_forward
    expect(page).to have_no_css("#matn_reader[open]")
  end

  it "keeps its controls clear of the player as it grows, and the page behind it out of reach" do
    start_listening(paged_lesson)
    open_reader

    bar_clear = lambda do
      page.evaluate_script(<<~JS)
        (() => {
          const bar = document.querySelector("#matn_reader [data-matn-reader-target='bar']").getBoundingClientRect()
          return bar.bottom <= document.getElementById("audio-player-container").getBoundingClientRect().top + 1
        })()
      JS
    end
    expect(bar_clear.call).to be(true)
    find("#audio-player [data-action='click->collapsible#toggle']").click
    wait_until("reader controls hidden under the player") { bar_clear.call }

    tick_inert = "!!document.querySelector('#today_lesson form[action*=completions] button').closest('[inert]')"
    expect(page.evaluate_script(tick_inert)).to be(true)
    expect(page.evaluate_script("!!document.getElementById('audio-player-container').closest('[inert]')")).to be(false)

    find("#matn_reader [data-matn-reader-target='previous']").send_keys(:left)
    expect(page).to have_css("#matn_reader", text: "ص 4 / 5")

    click_button I18n.t("programs.reader.close")
    expect(page).to have_no_css("#matn_reader[open]")
    expect(page.evaluate_script(tick_inert)).to be(false)
  end

  it "opens a lesson without a page at page 1, without the way back to the lesson's page" do
    visit learner_cohort_lesson_path(cohort, unpaged_lesson)
    open_reader

    within("#matn_reader") do
      expect(page).to have_text("ص 1 / 5")
      expect(reader_image_shows?(1)).to be(true)
      expect(page).to have_no_button(I18n.t("programs.reader.back_to_lesson"))
    end
  end

  it "turns the page with a swipe, right for the next one as in an Arabic book" do
    visit learner_cohort_lesson_path(cohort, paged_lesson)
    open_reader

    # Real touches through CDP, not synthetic PointerEvents: the browser then
    # applies touch-action and cancels the pointer when it claims the drag, as
    # a phone does.
    drag = lambda do |(from_x, from_y), (to_x, to_y)|
      page.driver.with_playwright_page do |pw|
        cdp = pw.context.new_cdp_session(pw)
        begin
          touch = ->(type, points) { cdp.send_message("Input.dispatchTouchEvent", params: { type: type, touchPoints: points }) }
          touch.call("touchStart", [ { x: from_x, y: from_y } ])
          (1..10).each { |step| touch.call("touchMove", [ { x: from_x + (to_x - from_x) * step / 10, y: from_y + (to_y - from_y) * step / 10 } ]) }
          touch.call("touchEnd", [])
        ensure
          cdp.detach
        end
      end
    end
    wait_until("page image not loaded") { page.evaluate_script("(() => { const img = document.querySelector('#matn_reader img'); return img.complete && img.naturalHeight > 0 })()") }
    top, height = page.evaluate_script("(() => { const r = document.querySelector('#matn_reader img').getBoundingClientRect(); return [ r.top, r.height ] })()")
    y = top + height / 2
    on_image = ->(x, at) { page.evaluate_script("document.elementFromPoint(#{x}, #{at}) === document.querySelector('#matn_reader img')") }
    expect(on_image.call(80, y)).to be(true)

    drag.call([ 80, y ], [ 260, y ])
    expect(page).to have_css("#matn_reader", text: "ص 4 / 5")
    drag.call([ 260, y ], [ 80, y ])
    drag.call([ 260, y ], [ 80, y ])
    expect(page).to have_css("#matn_reader", text: "ص 2 / 5")

    # Mostly vertical but past the swipe distance sideways: left to the scroller.
    expect(on_image.call(150, top + 2)).to be(true)
    drag.call([ 150, top + 2 ], [ 210, top + height - 2 ])
    expect(page).to have_no_css("#matn_reader", text: "ص 3 / 5", wait: 0.5)
    expect(page).to have_css("#matn_reader", text: "ص 2 / 5")
  end

  it "closes with its button and with Escape, leaving no extra history entry" do
    visit learner_cohort_lesson_path(cohort, paged_lesson)
    track_turbo_visits

    open_reader
    click_button I18n.t("programs.reader.close")
    expect(page).to have_no_css("#matn_reader[open]")
    wait_until("reader entry left in history") { page.evaluate_script("history.state?.matnReader") != true }

    open_reader
    page.send_keys(:escape)
    expect(page).to have_no_css("#matn_reader[open]")
    wait_until("reader entry left in history") { page.evaluate_script("history.state?.matnReader") != true }

    expect(turbo_visits).to be_empty
    page.go_back
    expect(page).to have_no_current_path(learner_cohort_lesson_path(cohort, paged_lesson))
  end

  it "is closed cleanly when ticking from the player replaces the screen" do
    start_listening(paged_lesson)
    track_turbo_visits
    open_reader

    find("#audio-player form[action*='completions'] button").click

    expect(page).to have_css("#today_screen", text: I18n.t("programs.today.heard"))
    expect(page).to have_no_css("#matn_reader[open]")
    wait_until("reader entry left in history") { page.evaluate_script("history.state?.matnReader") != true }
    expect(page).to have_current_path(learner_cohort_lesson_path(cohort, paged_lesson))
    expect(audio_playing?).to be(true)
    expect(turbo_visits).to be_empty

    open_reader
    expect(page).to have_css("#matn_reader", text: "ص 3 / 5")
  end
end
