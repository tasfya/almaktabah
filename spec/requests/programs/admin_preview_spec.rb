require "rails_helper"

# Before launch (switch off) a signed-in staff admin may try the learner side,
# including unpublished programs; everyone else still gets 404. Nothing an
# admin receives there may be cacheable by Cloudflare.
RSpec.describe "Admin preview of learner programs", type: :request do
  include Devise::Test::IntegrationHelpers

  include_context "with tenant domain"

  let(:admin) { create(:user, admin: true) }
  let(:staff) { create(:user, admin: false) }
  let(:learner) { create(:learner) }
  let(:program) { create(:program, title: "برنامج تجريبي", published: false).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.current) }
  let(:programs_index) { "/#{URI::DEFAULT_PARSER.escape("البرامج")}" }

  around do |example|
    caching = ActionController::Base.perform_caching
    ActionController::Base.perform_caching = true
    Rails.configuration.x.learners_enabled = false
    example.run
  ensure
    Rails.configuration.x.learners_enabled = true
    ActionController::Base.perform_caching = caching
  end

  def expect_not_public_cacheable
    expect(response.headers["Cache-Control"]).to match(/no-store|no-cache|private/)
    expect(response.headers["Cache-Control"]).not_to include("public")
  end

  def learner_get_paths
    item = create(:program_item, :lesson, program: program, position: 1)
    create(:cohort_slot, cohort: cohort, program_item: item, available_on: cohort.starts_on)
    exam_item = create(:program_item, :exam, program: program, position: 2, exam: create(:exam, :with_questions, program: program))
    create(:cohort_slot, cohort: cohort, program_item: exam_item, available_on: cohort.starts_on,
                         opens_at: 1.day.ago, closes_at: 2.weeks.from_now)
    enrollment = create(:enrollment, learner: learner, cohort: cohort, domain: domain)
    certificate = create(:certificate, enrollment: enrollment, domain: domain)
    [
      programs_index, program_path(program), certificate_path(certificate.number),
      reminder_opt_out_path(enrollment.generate_token_for(:reminders_off)),
      learner_dashboard_path, learner_cohort_path(cohort), learner_cohort_play_path(cohort, item),
      learner_cohort_exam_path(cohort, exam_item.exam), learner_account_path,
      new_learner_session_path, new_learner_registration_path
    ]
  end

  [ [ "a guest", nil ], [ "a non-admin staff user", :staff ] ].each do |label, who|
    context "as #{label}" do
      before { sign_in send(who), scope: :user if who }

      it "returns 404 on the learner routes" do
        [ programs_index, "/programs-x", "/my", "/learners/sign_up", "/learners/sign_in" ].each do |path|
          get path
          expect(response).to have_http_status(:not_found), path
        end
        post "/learners", params: { learner: { email: "x@example.com", password: "secret123", password_confirmation: "secret123", full_name: "س" } }
        expect(response).to have_http_status(:not_found)
        expect(Learner.count).to eq(0)
      end
    end
  end

  it "still returns 404 to a signed-in learner without an admin session" do
    sign_in learner, scope: :learner
    get learner_dashboard_path
    expect(response).to have_http_status(:not_found)
  end

  context "as a signed-in admin" do
    before { sign_in admin, scope: :user }

    it "serves every learner page, none of them publicly cacheable" do
      paths = learner_get_paths
      (paths.first(4) + paths.last(2)).each do |path|
        get path
        expect(response).to have_http_status(:ok), path
        expect_not_public_cacheable
      end

      sign_in learner, scope: :learner
      paths.drop(4).first(5).each do |path|
        get path
        expect(response.status).to be_in([ 200, 302 ]), path
        expect_not_public_cacheable
      end
    end

    it "lists and shows the unpublished program with its enroll button" do
      cohort
      get programs_index
      expect(response.body).to include("برنامج تجريبي")

      get program_path(program)
      expect(response.body).to include(I18n.t("programs.show.enroll_guest"))
    end

    it "lets the admin sign up as a learner and lands enrolled in the unpublished program" do
      post program_enrollments_path(program, cohort_id: cohort.id)
      expect(response).to redirect_to(new_learner_registration_path)
      expect_not_public_cacheable

      post "/learners", params: { learner: { email: "admin.learner@example.com", password: "secret123",
                                             password_confirmation: "secret123", full_name: "المشرف", gender: "male" } }

      created = Learner.find_by!(email: "admin.learner@example.com")
      expect(created).to be_confirmed
      expect(response).to redirect_to(learner_cohort_path(cohort))
      expect(created.enrollments.pluck(:cohort_id)).to eq([ cohort.id ])
      expect_not_public_cacheable
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it "enrolls an already signed-in learner in the unpublished program" do
      sign_in learner, scope: :learner
      post program_enrollments_path(program, cohort_id: cohort.id)

      expect(response).to redirect_to(learner_cohort_path(cohort))
      expect(learner.enrollments.pluck(:cohort_id)).to eq([ cohort.id ])
    end

    it "keeps the admin signed in when the learner signs out" do
      sign_in learner, scope: :learner
      delete destroy_learner_session_path

      get learner_dashboard_path
      expect(response).to redirect_to(new_learner_session_path)
      get "/avo"
      expect(response).not_to redirect_to(new_user_session_path)
    end

    it "leaves the public header without the programs link" do
      cohort
      get about_path
      expect(response.headers["Cache-Control"]).to include("public")
      expect(response.body).not_to include(programs_index)
    end
  end

  context "with the launch switch on" do
    around do |example|
      Rails.configuration.x.learners_enabled = true
      example.run
    end

    it "does not let a non-admin learner enroll in an unpublished program" do
      sign_in learner, scope: :learner
      post program_enrollments_path(program, cohort_id: cohort.id)

      expect(response).to have_http_status(:not_found)
      expect(learner.enrollments).to be_empty
    end

    it "keeps the program list off the edge cache for an admin" do
      sign_in admin, scope: :user
      get programs_index
      expect_not_public_cacheable
    end
  end
end
