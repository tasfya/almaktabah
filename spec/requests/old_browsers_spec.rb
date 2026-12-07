# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Old browsers", type: :request do
  let!(:domain) { create(:domain, host: "localhost") }
  let!(:scholar) { create(:scholar) }
  let!(:series) { create(:series, scholar: scholar, published: true, published_at: 1.day.ago) }
  let!(:lesson) { create(:lesson, series: series, published: true, published_at: 1.day.ago) }

  before do
    host! "localhost"
    create(:domain_assignment, domain: domain, assignable: series)
    create(:domain_assignment, domain: domain, assignable: lesson)
    search = instance_double(TypesenseSearch::MixedSearchService, call: empty_mixed_search_result)
    allow(TypesenseSearch::MixedSearchService).to receive(:new).and_return(search)
  end

  {
    "iOS 16 Safari" => "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1",
    "Android Chrome 109" => "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/109.0.0.0 Mobile Safari/537.36"
  }.each do |browser, user_agent|
    context "with #{browser}" do
      let(:headers) { { "User-Agent" => user_agent } }

      it "serves a series page" do
        get series_path(scholar, series), headers: headers
        expect(response).to have_http_status(:ok)
      end

      it "serves a lesson page" do
        get series_lesson_path(scholar, series, lesson), headers: headers
        expect(response).to have_http_status(:ok)
      end

      it "serves a search" do
        get root_path, params: { q: "tawhid" }, headers: headers
        expect(response).to have_http_status(:ok)
      end
    end
  end
end
