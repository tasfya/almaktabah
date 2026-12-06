require "rails_helper"

# The overview folds finished and future matn texts; links to an item row
# (sent in emails as /my/cohorts/:id#program_item_N) must still land on it.
RSpec.describe "Learner overview", type: :system, js: true do
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:learner) { create(:learner, password: "secret123", password_confirmation: "secret123") }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.current - 14) }
  let!(:enrollment) { create(:enrollment, learner: learner, cohort: cohort, domain: domain) }

  def scheduled(kind, position:, on:, **attributes)
    item = create(:program_item, kind, program: program, position: position, **attributes)
    create(:cohort_slot, cohort: cohort, program_item: item, available_on: on)
    item
  end

  let!(:done_matn) { scheduled(:book, position: 1, on: cohort.starts_on, book: create(:book, title: "متن الأصول الستة")) }
  let!(:done_lesson) { scheduled(:lesson, position: 2, on: cohort.starts_on, matn_item: done_matn) }
  let!(:current_matn) { scheduled(:book, position: 3, on: Date.current, book: create(:book, title: "متن كتاب التوحيد")) }
  let!(:current_lesson) { scheduled(:lesson, position: 4, on: Date.current, matn_item: current_matn) }
  let!(:future_matn) { scheduled(:book, position: 5, on: Date.current + 7, book: create(:book, title: "متن كشف الشبهات")) }
  let!(:future_lesson) { scheduled(:lesson, position: 6, on: Date.current + 7, matn_item: future_matn) }

  def row_id(item) = ActionView::RecordIdentifier.dom_id(item)
  def group(item) = find("details##{ActionView::RecordIdentifier.dom_id(item, :group)}", visible: :all)

  before do
    create(:lesson_completion, enrollment: enrollment, program_item: done_lesson)
    visit new_learner_session_path
    fill_in "learner_email", with: learner.email
    fill_in "learner_password", with: "secret123"
    find("form#new_learner [type=submit]").click
    expect(page).to have_no_current_path(new_learner_session_path)
  end

  it "opens only the current matn, and the one holding an item named in the URL" do
    visit learner_cohort_path(cohort)
    expect(group(current_matn)).to match_selector("[open]")
    expect(group(done_matn)).not_to match_selector("[open]")
    expect(page).to have_no_css("##{row_id(future_lesson)}")

    visit "#{learner_cohort_path(cohort)}##{row_id(done_lesson)}"
    expect(page).to have_css("##{row_id(done_lesson)}")
    expect(group(done_matn)).to match_selector("[open]")

    # Chromium unfolds <details> on a real fragment navigation by itself;
    # these two paths do not navigate, so only the Stimulus controller opens them.
    page.execute_script("history.replaceState(null, '', '##{row_id(future_lesson)}'); window.dispatchEvent(new HashChangeEvent('hashchange'))")
    expect(page).to have_css("##{row_id(future_lesson)}")
  end

  it "opens the matn holding the anchor after a Turbo visit" do
    visit learner_cohort_path(cohort)
    page.execute_script("Turbo.visit('#{learner_cohort_path(cohort)}##{row_id(future_lesson)}')")

    expect(page).to have_css("##{row_id(future_lesson)}")
    expect(group(future_matn)).to match_selector("[open]")
  end

  it "folds and unfolds a matn on tap" do
    visit learner_cohort_path(cohort)

    find("##{ActionView::RecordIdentifier.dom_id(future_matn, :group_summary)}").click
    expect(page).to have_no_css("##{row_id(future_lesson)}")
    group(future_matn).find("details > summary", text: "الأسبوع 4").click
    expect(page).to have_css("##{row_id(future_lesson)}")
  end
end
