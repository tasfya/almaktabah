require "rails_helper"

# The Today screen on a phone: today's lesson with its matn page, the tick, and
# the done state that replaces it, without a horizontal scroll.
RSpec.describe "Learner Today screen", type: :system, js: true do
  include ActiveSupport::Testing::TimeHelpers

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:learner) { create(:learner, password: "secret123", password_confirmation: "secret123") }
  let(:program) { create(:program, title: "متون التوحيد", published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, name: "دفعة ١٤٤٨", starts_on: Date.new(2025, 11, 8)) }
  let(:matn_book) do
    create(:book, title: "متن ثلاثة الأصول وأدلتها مع زيادة في العنوان ليطول السطر على الهاتف").tap do |book|
      book.file.attach(io: File.open(Rails.root.join("spec/files/sample.pdf")), filename: "usul.pdf")
      create(:book_page, book: book, number: 1)
      create(:book_page, book: book, number: 4)
    end
  end

  def scheduled(kind, position:, on:, **attributes)
    create(:program_item, kind, program: program, position: position, **attributes).tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: on)
    end
  end

  def screen_width_fits?
    page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
  end

  before do
    travel_to riyadh.local(2025, 11, 9, 10)
    enrollment = create(:enrollment, learner: learner, cohort: cohort, domain: domain)
    matn = scheduled(:book, position: 1, on: Date.new(2025, 11, 8), book: matn_book)
    first = scheduled(:lesson, position: 2, on: Date.new(2025, 11, 8), matn_item: matn, title_override: "شرح ثلاثة الأصول ١")
    scheduled(:lesson, position: 3, on: Date.new(2025, 11, 9), matn_item: matn, matn_page: 4, title_override: "شرح ثلاثة الأصول ٢")
    scheduled(:lesson, position: 4, on: Date.new(2025, 11, 10), matn_item: matn, title_override: "شرح ثلاثة الأصول ٣")
    create(:lesson_completion, enrollment: enrollment, program_item: first)

    page.driver.with_playwright_page { |pw| pw.viewport_size = { width: 360, height: 760 } }
    visit new_learner_session_path
    fill_in "learner_email", with: learner.email
    fill_in "learner_password", with: "secret123"
    find("form#new_learner [type=submit]").click
    expect(page).to have_no_current_path(new_learner_session_path)
  end

  after { travel_back }

  it "shows today's lesson with its matn page, ticks it and shows the done state" do
    visit learner_dashboard_path

    within(".today_screen") do
      expect(page).to have_text(I18n.t("programs.today.todays_lesson"))
      expect(page).to have_text("متن ثلاثة الأصول وأدلتها مع زيادة في العنوان ليطول السطر على الهاتف · الدرس 2")
      expect(page).to have_text("المتن · من ص 4")
      expect(page).to have_css(".today_matn img")
    end
    expect(screen_width_fits?).to be(true)

    click_button I18n.t("programs.today.tick")

    within(".today_screen") do
      expect(page).to have_text(I18n.t("programs.today.heard_today"))
      expect(page).to have_text("الدرس التالي: الدرس 3 · غدًا")
      expect(page).to have_no_button(I18n.t("programs.today.tick"))
    end
    expect(LessonCompletion.count).to eq(2)
    expect(screen_width_fits?).to be(true)
  end

  it "shows two programs at once, each with its own matn reader and tick" do
    other_program = create(:program, title: "برنامج الفقه", published: true).tap { |p| p.update!(domains: [ domain ]) }
    other_cohort = create(:cohort, program: other_program, starts_on: Date.new(2025, 11, 8))
    create(:enrollment, learner: learner, cohort: other_cohort, domain: domain)
    matn = create(:program_item, :book, program: other_program, position: 1, book: matn_book, title_override: "متن الفقه")
    lessons = [ 8, 9 ].map.with_index(2) do |day, position|
      create(:program_item, :lesson, program: other_program, position: position, matn_item: matn).tap do |item|
        create(:cohort_slot, cohort: other_cohort, program_item: item, available_on: Date.new(2025, 11, day))
      end
    end
    create(:cohort_slot, cohort: other_cohort, program_item: matn, available_on: Date.new(2025, 11, 8))

    visit learner_dashboard_path

    expect(all(".today_screen").map { _1["data-today-cohort"] }).to eq([ other_cohort.id.to_s, cohort.id.to_s ])
    expect(screen_width_fits?).to be(true)

    within(".today_screen[data-today-cohort='#{cohort.id}']") { find(".today_matn a", match: :first).click }
    expect(page).to have_css(".matn_reader[open]", count: 1)
    expect(page).to have_css(".today_screen[data-today-cohort='#{cohort.id}'] .matn_reader[open]")
    find(".matn_reader[open] button[aria-label='#{I18n.t("programs.reader.close")}']").click
    expect(page).to have_no_css(".matn_reader[open]")

    within(".today_screen[data-today-cohort='#{other_cohort.id}']") do
      expect(page).to have_text("متن الفقه · الدرس 1")
      click_button I18n.t("programs.today.tick")
      expect(page).to have_text("متن الفقه · الدرس 2")
    end
    within(".today_screen[data-today-cohort='#{cohort.id}']") { expect(page).to have_button(I18n.t("programs.today.tick")) }
    expect(LessonCompletion.where(program_item: lessons).count).to eq(1)
    page.driver.with_playwright_page { |pw| pw.screenshot(path: ENV["SHOT"], fullPage: true) } if ENV["SHOT"]
  end
end
