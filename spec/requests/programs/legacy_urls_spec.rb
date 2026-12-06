require "rails_helper"

# Links already sent to learners in emails must keep answering as they do.
RSpec.describe "Learner URLs sent in emails", type: :request do
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers

  include_context "with tenant domain"

  let(:riyadh) { Time.find_zone("Asia/Riyadh") }
  let(:learner) { create(:learner) }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.new(2025, 11, 8)) }
  let!(:enrollment) { create(:enrollment, learner: learner, cohort: cohort, domain: domain) }
  let!(:lesson_item) do
    create(:program_item, :lesson, program: program, position: 1).tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: Date.new(2025, 11, 8))
    end
  end
  let(:exam) { create(:exam, :with_questions, program: program) }
  let!(:exam_item) do
    create(:program_item, :exam, program: program, position: 2, exam: exam).tap do |item|
      create(:cohort_slot, cohort: cohort, program_item: item, available_on: Date.new(2025, 11, 19),
                           opens_at: riyadh.local(2025, 11, 19), closes_at: riyadh.local(2025, 11, 21, 22))
    end
  end

  around { |example| travel_to(riyadh.local(2025, 11, 20, 12)) { example.run } }

  it "sends a signed-out learner to sign in" do
    [ "/my", "/my/cohorts/#{cohort.id}", "/my/cohorts/#{cohort.id}/play/#{lesson_item.id}",
      "/my/cohorts/#{cohort.id}/exams/#{exam.id}" ].each do |path|
      get path

      expect(response).to redirect_to(new_learner_session_path), path
    end
  end

  context "when signed in" do
    before { sign_in learner }

    it "serves /my and the cohort page, whose items keep their anchors" do
      get "/my"
      expect(response).to have_http_status(:ok)

      get "/my/cohorts/#{cohort.id}"
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css("#program_item_#{lesson_item.id}")).to be_present
    end

    it "sends the HTML play link to the cohort page" do
      get "/my/cohorts/#{cohort.id}/play/#{lesson_item.id}"

      expect(response).to redirect_to("/my/cohorts/#{cohort.id}")
    end

    it "serves the exam page" do
      create(:lesson_completion, enrollment: enrollment, program_item: lesson_item)

      get "/my/cohorts/#{cohort.id}/exams/#{exam.id}"

      expect(response).to have_http_status(:ok)
    end
  end
end
