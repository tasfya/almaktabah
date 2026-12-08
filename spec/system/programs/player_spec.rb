require "rails_helper"

# The learner player adds skip, speed and resume around the site's <audio>;
# the public library's player stays as it was.
RSpec.describe "Learner player", type: :system, js: true do
  include ActiveSupport::Testing::TimeHelpers

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:learner) { create(:learner, password: "secret123", password_confirmation: "secret123") }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.new(2025, 11, 8)) }
  let!(:enrollment) { create(:enrollment, learner: learner, cohort: cohort, domain: domain) }
  let!(:lesson_item) do
    create(:program_item, :lesson, program: program, position: 1, title_override: "شرح الأصول ١").tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: Date.new(2025, 11, 8))
    end
  end

  def audio_property(name)
    page.evaluate_script("document.querySelector('#audio-player audio').#{name}")
  end

  def wait_until(message)
    page.document.synchronize { raise Capybara::ExpectationNotMet, message unless yield }
  end

  def open_player
    visit learner_cohort_lesson_path(cohort, lesson_item)
    click_button I18n.t("programs.today.listen")
    expect(page).to have_css("#lesson_player_controls")
    wait_until("audio metadata not loaded") { audio_property("readyState").to_i >= 1 }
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

  it "skips back 15 and forward 30 seconds and cycles the speed, remembered on the next play" do
    open_player
    page.execute_script("const a = document.querySelector('#audio-player audio'); a.pause(); a.currentTime = 10")

    click_button I18n.t("programs.player.forward")
    wait_until("forward did not seek") { audio_property("currentTime").between?(39.5, 40.5) }
    click_button I18n.t("programs.player.back")
    wait_until("back did not seek") { audio_property("currentTime").between?(24.5, 25.5) }
    click_button I18n.t("programs.player.forward")
    click_button I18n.t("programs.player.forward")
    # Chrome refines an MP3's duration once it has decoded the end, so a seek
    # to the first estimate can land a few hundredths of a second short.
    wait_until("forward did not stop at the end") { audio_property("duration") - audio_property("currentTime") < 0.5 }

    click_button I18n.t("programs.player.speed")
    expect(page).to have_button(I18n.t("programs.player.speed"), text: "1.25×")
    expect(audio_property("playbackRate")).to eq(1.25)

    open_player
    expect(page).to have_button(I18n.t("programs.player.speed"), text: "1.25×")
    expect(audio_property("playbackRate")).to eq(1.25)
  end

  it "saves the position on pause and resumes there on the next play" do
    open_player
    page.execute_script("const a = document.querySelector('#audio-player audio'); a.currentTime = 21; a.pause()")
    wait_until("position not saved") { LessonPosition.find_by(enrollment: enrollment)&.seconds == 21 }

    visit learner_cohort_lesson_path(cohort, lesson_item)
    expect(page).to have_css("#today_resume", text: "0:21")

    open_player
    wait_until("did not resume") { audio_property("currentTime") >= 21 }
  end

  it "keeps its place across a Turbo visit, resuming only when the lesson is first loaded" do
    LessonPosition.create!(enrollment: enrollment, program_item: lesson_item, seconds: 21)
    open_player
    wait_until("did not resume") { audio_property("currentTime") >= 21 }
    page.execute_script("const a = document.querySelector('#audio-player audio'); a.currentTime = 40; a.pause()")
    wait_until("position not saved") { LessonPosition.find_by(enrollment: enrollment)&.seconds == 40 }

    click_link I18n.t("programs.dashboard.open_cohort")
    expect(page).to have_no_css("#today_lesson")
    expect(page).to have_css("#lesson_player_controls")
    sleep 0.3
    expect(audio_property("currentTime")).to be_within(1).of(40)
  end

  it "resumes from this browser's copy when the last save could not reach the server" do
    visit learner_cohort_lesson_path(cohort, lesson_item)
    page.execute_script("localStorage.setItem('lesson-pos:#{cohort.id}:#{lesson_item.id}', JSON.stringify({ seconds: 17, at: Date.now() }))")

    open_player
    wait_until("did not resume from localStorage") { audio_property("currentTime") >= 17 }
    expect(audio_property("currentTime")).to be < 30
  end

  describe "the tick prompt" do
    let(:prompt) { "#player_tick_#{ActionView::RecordIdentifier.dom_id(lesson_item)}" }

    before do
      lesson_item.lesson.audio.attach(io: File.open(Rails.root.join("spec/files/long_audio.mp3")), filename: "long.mp3", content_type: "audio/mpeg")
    end

    it "waits for the last minute, then stays and ticks the lesson" do
      open_player
      page.execute_script("document.querySelector('#audio-player audio').pause()")
      expect(page).to have_no_css(prompt, visible: :visible)

      page.execute_script("document.querySelector('#audio-player audio').currentTime = 125")
      expect(page).to have_css(prompt, visible: :visible, text: "هل أتممت سماع")

      page.execute_script("document.querySelector('#audio-player audio').currentTime = 10")
      wait_until("did not seek back") { audio_property("currentTime") < 20 }
      expect(page).to have_css(prompt, visible: :visible)

      within(prompt) { click_button I18n.t("programs.cohort.tick") }
      expect(page).to have_css(prompt, visible: :visible, text: I18n.t("programs.cohort.ticked_thanks"))
      expect(LessonCompletion.where(enrollment: enrollment, program_item: lesson_item)).to exist
    end

    it "shows at once when resuming inside the last minute" do
      LessonPosition.create!(enrollment: enrollment, program_item: lesson_item, seconds: 150)
      open_player

      expect(page).to have_css(prompt, visible: :visible)
    end

    it "never shows for a lesson already ticked" do
      create(:lesson_completion, enrollment: enrollment, program_item: lesson_item)
      open_player
      page.execute_script("const a = document.querySelector('#audio-player audio'); a.pause(); a.currentTime = 170")
      wait_until("did not seek") { audio_property("currentTime") >= 169 }

      expect(page).to have_no_css(prompt, visible: :visible)
    end
  end

  it "leaves the public lecture player without the learner controls" do
    scholar = create(:scholar)
    lecture = create(:lecture, scholar: scholar, video: nil).tap { |l| l.update!(domains: [ domain ]) }

    visit lecture_path(scholar, lecture, kind: lecture.kind_for_url)
    find("form[data-controller='play-button'] button[data-play-button-target='button']").click
    expect(page).to have_css("#audio-player #lecture_#{lecture.id}_player_content")

    expect(page).to have_no_css("#lesson_player_controls")
    expect(page).to have_no_css("[data-controller~='lesson-player']")
    expect(page).to have_no_button(I18n.t("programs.player.speed"))
  end
end
