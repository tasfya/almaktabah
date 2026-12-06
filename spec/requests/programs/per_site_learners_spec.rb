require "rails_helper"

# Sign-up and the programs pages open only on a site with a published
# program. An existing learner's account, progress, certificates and mail
# links stay on any site that carries a program, so unpublishing it for a
# while strands nobody. A site without any program stays 404 throughout.
RSpec.describe "Learners per site", type: :request do
  include Devise::Test::IntegrationHelpers

  include_context "with tenant domain"

  let(:programs_index) { "/#{URI::DEFAULT_PARSER.escape("البرامج")}" }
  let(:program) { create(:program, published: true).tap { |p| p.update!(domains: [ domain ]) } }
  let(:cohort) { create(:cohort, program: program, starts_on: Date.current) }
  let(:enrollment) { create(:enrollment, cohort: cohort, domain: domain) }
  let(:certificate) { create(:certificate, enrollment: enrollment, domain: domain) }

  def statuses
    paths = {
      sign_up: "/learners/sign_up", programs: programs_index, sign_in: "/learners/sign_in",
      dashboard: "/my", certificate: certificate_path(certificate),
      opt_out: reminder_opt_out_path(token: enrollment.generate_token_for(:reminders_off))
    }
    paths.transform_values do |path|
      get path
      response.status
    end
  end

  it "opens everything on a site with a published program" do
    certificate

    expect(statuses).to eq(sign_up: 200, programs: 200, sign_in: 200, dashboard: 302, certificate: 200, opt_out: 200)
  end

  it "keeps accounts, certificates and opt-out links but closes sign-up while the program is unpublished" do
    certificate
    program.update!(published: false)

    expect(statuses).to eq(sign_up: 404, programs: 404, sign_in: 200, dashboard: 302, certificate: 200, opt_out: 200)
  end

  it "keeps an enrolled learner's area while the program is unpublished, without a sign-up link" do
    program.update!(published: false)
    sign_in enrollment.learner
    get "/my"
    expect(response).to have_http_status(:ok)

    sign_out enrollment.learner
    get "/learners/sign_in"
    expect(response.body).not_to include("/learners/sign_up")
  end

  it "answers 404 on every learner path on a site without any program, even with an enrollment there" do
    certificate
    program.update!(domains: [ other_domain ])

    expect(statuses.values).to all(eq(404))
  end

  it "still lets a staff admin preview on a site without a published program" do
    create(:program, published: true).update!(domains: [ other_domain ])
    sign_in create(:user, admin: true)
    get programs_index

    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "serves sign-up only on the site whose program is published" do
    create(:program, published: true).update!(domains: [ other_domain ])
    get "/learners/sign_up"
    expect(response).to have_http_status(:not_found)

    host! other_domain.host
    get "/learners/sign_up"
    expect(response).to have_http_status(:ok)
  end
end
