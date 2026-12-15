# frozen_string_literal: true

module Api
  class BaseController < ActionController::API
    before_action :authenticate_api_token!

    private

    def authenticate_api_token!
      expected_token = Rails.application.credentials.dig(:api, :download_token) ||
                       ENV["YOUTUBE_DOWNLOAD_API_TOKEN"]

      unless expected_token.present? && ActiveSupport::SecurityUtils.secure_compare(bearer_token.to_s, expected_token)
        render json: { error: "Unauthorized" }, status: :unauthorized
      end
    end

    def bearer_token
      request.headers["Authorization"]&.split("Bearer ")&.last
    end
  end
end
