require "httparty"

module ElevenLabs
  class Client
    BASE_URL = "https://api.elevenlabs.io/v1".freeze
    MODEL_ID = "scribe_v3".freeze

    class Error < StandardError; end
    class QuotaExceeded < Error; end

    Subscription = Data.define(:credits_used, :credit_limit, :resets_at) do
      def credits_left = credit_limit - credits_used
    end

    def self.configured? = ENV["ELEVENLABS_API_KEY"].present?

    def initialize(api_key: ENV.fetch("ELEVENLABS_API_KEY"))
      @api_key = api_key
    end

    def subscription
      body = request(:get, "/user/subscription", timeout: 30)
      Subscription.new(
        credits_used: body.fetch("character_count"),
        credit_limit: body.fetch("character_limit"),
        resets_at: Time.zone.at(body.fetch("next_character_count_reset_unix"))
      )
    end

    # ElevenLabs bills the audio as soon as it accepts the request, so the read
    # timeout is long enough for multi-hour lessons rather than failing and
    # paying for a transcript we never receive.
    def transcribe(audio_url:, language_code: "ar")
      request(:post, "/speech-to-text", timeout: 1800, multipart: true, body: {
        model_id: MODEL_ID,
        cloud_storage_url: audio_url,
        language_code: language_code,
        tag_audio_events: false,
        timestamps_granularity: "word"
      })
    end

    private

    def request(method, path, timeout:, **options)
      response = HTTParty.public_send(method, "#{BASE_URL}#{path}",
        headers: { "xi-api-key" => @api_key }, timeout: timeout, **options)
      return response.parsed_response if response.success?

      detail = response.parsed_response.is_a?(Hash) ? response.parsed_response["detail"] : nil
      status = detail.is_a?(Hash) ? detail["status"] : nil
      message = "ElevenLabs #{method.upcase} #{path} failed (#{response.code}): #{detail || response.body}"
      raise QuotaExceeded, message if status == "quota_exceeded"

      raise Error, message
    end
  end
end
