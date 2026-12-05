# frozen_string_literal: true

require "rails_helper"

# Before launch, a staff admin signed into the dashboard opens an unpublished
# program, signs up as a learner in the same browser and goes through it to
# the certificate.
RSpec.describe "Journey: an admin previews an unpublished program", type: :system, js: true do
  include ActiveSupport::Testing::TimeHelpers
  include Warden::Test::Helpers

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:admin) { create(:user, admin: true) }
  let(:program) { create(:program, title: "الأصول الثلاثة", published: false).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, name: "تجربة المشرف", starts_on: Date.new(2025, 11, 8)) }
  let(:exam) { create(:exam, :with_questions, program: program, title: "اختبار الأصول الثلاثة") }
  let(:lesson) { create(:program_item, :lesson, program: program, position: 1, title_override: "الدرس الأول") }

  around do |example|
    Rails.configuration.x.learners_enabled = false
    example.run
  ensure
    Rails.configuration.x.learners_enabled = true
  end

  before do
    travel_to riyadh.local(2025, 11, 9, 10)
    create(:cohort_slot, cohort: cohort, program_item: lesson, available_on: cohort.starts_on)
    exam_item = create(:program_item, :exam, program: program, position: 2, exam: exam)
    create(:cohort_slot, cohort: cohort, program_item: exam_item, available_on: cohort.starts_on,
                         opens_at: riyadh.local(2025, 11, 8), closes_at: riyadh.local(2025, 11, 30))
    login_as admin, scope: :user
  end

  after do
    travel_back
    Warden.test_reset!
  end

  it "signs up, enrolls, studies, passes the exam and opens the certificate" do
    visit programs_path
    click_link "الأصول الثلاثة"
    expect(page).to have_text("تجربة المشرف")

    click_button I18n.t("programs.show.enroll_guest")
    fill_in I18n.t("programs.learner_auth.full_name"), with: "المشرف"
    find("label", exact_text: I18n.t("programs.learner_auth.male")).click
    fill_in I18n.t("auth.email"), with: "admin.learner@example.com"
    fill_in I18n.t("auth.password"), with: "secret123"
    fill_in I18n.t("auth.password_confirmation"), with: "secret123"
    click_button I18n.t("programs.learner_auth.sign_up")

    expect(page).to have_text(I18n.t("programs.enrollments.enrolled"))
    find("button[aria-label='#{I18n.t("programs.cohort.tick_label", title: "الدرس الأول")}']").click
    expect(page).to have_css("button[aria-label='#{I18n.t("programs.cohort.untick_label", title: "الدرس الأول")}']")

    click_link "اختبار الأصول الثلاثة"
    exam.questions.includes(:choices).order(:position).each do |question|
      find("input[name='answers[#{question.id}]'][value='#{question.correct_choice.id}']").click
    end
    accept_confirm { click_button I18n.t("programs.exam.submit") }
    expect(page).to have_text("نتيجتك 100٪")

    click_link I18n.t("programs.exam.back")
    click_link I18n.t("programs.cohort.open_certificate")
    expect(page).to have_text(I18n.t("programs.certificate.valid"))
    expect(page).to have_text("المشرف")
  end
end
