# Spends the ElevenLabs credits left in the current billing period on
# transcripts, in the last hours before they reset. Runs hourly; outside the
# window it only reads the subscription. Each run works for at most RUN_LIMIT
# and the next hourly run picks up where it stopped.
class ElevenLabsCreditSpendJob < ApplicationJob
  queue_as :low
  limits_concurrency to: 1, key: "eleven_labs_credit_spend", duration: 2.hours

  WINDOW = 36.hours
  RUN_LIMIT = 50.minutes
  # Measured on scribe: 32 credits for 105.6 s of audio.
  CREDITS_PER_AUDIO_SECOND = 0.31
  # Assumes 32 kbps, the lowest bitrate in the library, so a blob without a
  # known duration is over- rather than under-estimated.
  FALLBACK_BYTES_PER_SECOND = 4_000
  # Most pages per credit first: fatwas are a few minutes each, lectures about
  # ten, lessons over an hour and a half.
  MODEL_ORDER = [ Fatwa, Lecture, Lesson ].freeze
  REFRESH_EVERY = 25
  MAX_FAILURES_IN_A_ROW = 5
  CANDIDATE_BATCH = 200

  def perform
    unless ElevenLabs::Client.configured?
      Rails.logger.info "[ElevenLabsCreditSpend] ELEVENLABS_API_KEY not set, skipping"
      return
    end

    @client = ElevenLabs::Client.new
    @deadline = RUN_LIMIT.from_now
    @skipped = Hash.new { |h, k| h[k] = [] }

    subscription = @client.subscription
    if Time.current < subscription.resets_at - WINDOW
      Rails.logger.info "[ElevenLabsCreditSpend] Window opens at #{subscription.resets_at - WINDOW}"
      return
    end

    spend(subscription.credits_left)
  end

  private

  def spend(credits_left)
    done = 0
    @failures_in_a_row = 0
    Rails.logger.info "[ElevenLabsCreditSpend] Starting with #{credits_left} credits left"

    while Time.current < @deadline && @failures_in_a_row < MAX_FAILURES_IN_A_ROW
      record, estimate = next_candidate(credits_left)
      unless record
        Rails.logger.info "[ElevenLabsCreditSpend] Nothing left that fits #{credits_left} credits"
        break
      end

      transcribe(record)
      done += 1
      credits_left -= estimate
      credits_left = @client.subscription.credits_left if (done % REFRESH_EVERY).zero?
    end

    Rails.logger.info "[ElevenLabsCreditSpend] Transcribed #{done} records, about #{credits_left} credits left"
  rescue ElevenLabs::Client::QuotaExceeded => e
    Rails.logger.info "[ElevenLabsCreditSpend] Out of credits after #{done} records: #{e.message}"
  end

  def transcribe(record)
    response = @client.transcribe(audio_url: self.class.audio_url(record))
    record.update!(transcription_json: ElevenLabs::TranscriptFormatter.new(response).to_json)
    @failures_in_a_row = 0
  rescue ElevenLabs::Client::QuotaExceeded
    raise
  rescue StandardError => e
    @skipped[record.class] << record.id
    @failures_in_a_row += 1
    Rails.logger.error "[ElevenLabsCreditSpend] #{record.class.name}##{record.id} failed: #{e.class}: #{e.message}"
  end

  def next_candidate(credits_left)
    MODEL_ORDER.each do |klass|
      self.class.candidates(klass).where.not(id: @skipped[klass]).limit(CANDIDATE_BATCH).each do |record|
        estimate = self.class.estimated_credits(record)
        return [ record, estimate ] if estimate <= credits_left
      end
    end
    nil
  end

  class << self
    def candidates(klass)
      klass.published
        .where(transcription_json: [ nil, "" ])
        .joins(:final_audio_attachment)
        .includes(final_audio_attachment: :blob)
        .order(published_at: :desc, id: :desc)
    end

    def estimated_credits(record)
      blob = record.final_audio.blob
      seconds = record.try(:duration).presence ||
        blob.metadata["duration"].presence ||
        blob.byte_size.to_f / FALLBACK_BYTES_PER_SECOND
      (seconds.to_f * CREDITS_PER_AUDIO_SECOND).ceil
    end

    # Blob keys hold Arabic names and spaces; ElevenLabs needs them escaped.
    def audio_url(record)
      host, path = record.attachment_url(record.final_audio).match(%r{\A(https://[^/]+)/(.*)\z}).captures
      "#{host}/#{path.split('/').map { |segment| ERB::Util.url_encode(segment) }.join('/')}"
    end
  end
end
