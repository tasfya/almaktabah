require "rails_helper"

# Learners are open only on a site with a published program: another site of
# the same app keeps 404 on every learner path and shows no programs link.
RSpec.describe "Learners per site", type: :request do
  include Devise::Test::IntegrationHelpers

  include_context "with tenant domain"

  let(:programs_index) { "/#{URI::DEFAULT_PARSER.escape("البرامج")}" }

  before { create(:program, published: true).update!(domains: [ other_domain ]) }

  [ "/learners/sign_up", "/learners/sign_in", "/my" ].each do |path|
    it "returns not found for GET #{path} on a site without a published program" do
      get path

      expect(response).to have_http_status(:not_found)
    end
  end

  it "returns not found for the programs index on a site without a published program" do
    get programs_index

    expect(response).to have_http_status(:not_found)
  end

  it "serves the sign-up page on the site with the published program" do
    host! other_domain.host
    get "/learners/sign_up"

    expect(response).to have_http_status(:ok)
  end

  it "still lets a staff admin preview on a site without a published program" do
    sign_in create(:user, admin: true)
    get programs_index

    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "opens the site once its own program is published" do
    program = create(:program, published: false).tap { |p| p.update!(domains: [ domain ]) }
    get "/learners/sign_up"
    expect(response).to have_http_status(:not_found)

    program.update!(published: true)
    get "/learners/sign_up"
    expect(response).to have_http_status(:ok)
  end
end
