require "rails_helper"

# The learner player saves where the learner stopped in each lesson, so the
# next play resumes there on any device.
RSpec.describe "Learner listening positions", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  include_context "with tenant domain"

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let(:learner) { create(:learner) }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.new(2025, 11, 8)) }
  let!(:enrollment) { create(:enrollment, learner: learner, cohort: cohort, domain: domain) }

  def scheduled(position:, on: Date.new(2025, 11, 8), **attributes)
    create(:program_item, :lesson, program: program, position: position, **attributes).tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: on)
    end
  end

  let!(:lesson_item) { scheduled(position: 1) }

  around { |example| travel_to(riyadh.local(2025, 11, 9, 10)) { example.run } }

  before { sign_in learner }

  def save(item, seconds, cohort: self.cohort)
    patch learner_cohort_position_path(cohort, item), params: { seconds: seconds }
  end

  it "saves the position, then updates it" do
    save(lesson_item, 75)

    expect(response).to have_http_status(:no_content)
    expect(LessonPosition.sole).to have_attributes(enrollment: enrollment, program_item: lesson_item, seconds: 75)

    save(lesson_item, "312")

    expect(response).to have_http_status(:no_content)
    expect(LessonPosition.sole.seconds).to eq(312)
  end

  it "refuses a lesson that is not released yet" do
    save(scheduled(position: 2, on: Date.new(2025, 11, 10)), 10)

    expect(response).to have_http_status(:not_found)
    expect(LessonPosition.count).to eq(0)
  end

  it "refuses a lesson an admin has hidden" do
    lesson_item.update!(hidden: true)
    save(lesson_item, 10)

    expect(response).to have_http_status(:not_found)
    expect(LessonPosition.count).to eq(0)
  end

  it "refuses an item that is not a lesson of this program" do
    other = create(:program_item, :lesson)
    save(other, 10)

    expect(response).to have_http_status(:not_found)
  end

  it "refuses a hidden transcript book and any other non-lesson item of the program" do
    book = create(:program_item, :book, program: program, position: 2, hidden: true)
    exam = create(:program_item, :exam, program: program, position: 3)
    create(:cohort_slot, cohort: cohort, program_item: book, available_on: Date.new(2025, 11, 8))
    create(:cohort_slot, cohort: cohort, program_item: exam, available_on: Date.new(2025, 11, 8),
                         opens_at: riyadh.local(2025, 11, 8), closes_at: riyadh.local(2025, 11, 12, 22))

    [ book, exam ].each do |item|
      save(item, 10)
      expect(response).to have_http_status(:not_found)
    end
    expect(LessonPosition.count).to eq(0)
  end

  it "saves nothing for a signed-out visitor" do
    sign_out learner
    save(lesson_item, 10)

    expect(response).not_to have_http_status(:no_content)
    expect(LessonPosition.count).to eq(0)
  end

  it "refuses another learner's cohort" do
    other_cohort = create(:cohort, program: program, starts_on: Date.new(2025, 11, 8))
    create(:enrollment, cohort: other_cohort, domain: domain)
    save(lesson_item, 10, cohort: other_cohort)

    expect(response).to have_http_status(:not_found)
    expect(LessonPosition.count).to eq(0)
  end

  [ "-1", "12.5", "abc", "", "99999999999999999999", nil ].each do |seconds|
    it "answers 422 to seconds=#{seconds.inspect}" do
      save(lesson_item, seconds)

      expect(response).to have_http_status(:unprocessable_content)
      expect(LessonPosition.count).to eq(0)
    end
  end

  it "hands the saved position to the player and shows it on the lesson card" do
    save(lesson_item, 125)
    get learner_cohort_play_path(cohort, lesson_item), headers: { "Accept" => "text/vnd.turbo-stream.html" }

    player = Nokogiri::HTML(response.body).at_css("[data-controller='lesson-player']")
    expect(player["data-lesson-player-start-at-value"]).to eq("125")
    expect(player["data-lesson-player-position-url-value"]).to eq(learner_cohort_position_path(cohort, lesson_item))
    expect(player["data-lesson-player-storage-key-value"]).to eq("lesson-pos:#{cohort.id}:#{lesson_item.id}")

    get learner_cohort_lesson_path(cohort, lesson_item)

    expect(Nokogiri::HTML(response.body).at_css("#today_resume").text.squish).to eq("تابِع من حيث توقفت · 2:05")
  end

  it "starts at zero and shows no resume line before anything is saved" do
    get learner_cohort_play_path(cohort, lesson_item), headers: { "Accept" => "text/vnd.turbo-stream.html" }

    expect(Nokogiri::HTML(response.body).at_css("[data-lesson-player-start-at-value]")["data-lesson-player-start-at-value"]).to eq("0")

    get learner_cohort_lesson_path(cohort, lesson_item)

    expect(response.body).not_to include("today_resume")
  end

  it "is gone with the enrollment and with the lesson item" do
    save(lesson_item, 30)
    lesson_item.destroy!

    expect(LessonPosition.count).to eq(0)

    other = scheduled(position: 3)
    save(other, 30)
    enrollment.destroy!

    expect(LessonPosition.count).to eq(0)
  end
end
