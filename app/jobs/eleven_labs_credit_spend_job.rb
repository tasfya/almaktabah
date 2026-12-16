# Spends the ElevenLabs credits left in the current billing period on
# transcripts, in the last hours before they reset. Runs hourly; outside the
# window it only reads the subscription. Each run works for at most RUN_LIMIT
# and the next hourly run picks up where it stopped.
class ElevenLabsCreditSpendJob < ApplicationJob
  queue_as :low
  limits_concurrency to: 1, key: "eleven_labs_credit_spend", duration: 2.hours

  # A full month's credits take about four hours to spend. Kept short so the
  # account stays usable for other work until the last night.
  WINDOW = 10.hours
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
    subscription = @client.subscription
    if Time.current < subscription.resets_at - WINDOW
      Rails.logger.info "[ElevenLabsCreditSpend] Window opens at #{subscription.resets_at - WINDOW}"
      return
    end

    # Never past the reset: the next period's credits are not leftovers.
    @deadline = [ RUN_LIMIT.from_now, subscription.resets_at ].min
    @skip_key = "eleven_labs_credit_spend/skipped/#{subscription.resets_at.to_i}"
    @skipped = Rails.cache.read(@skip_key) || []
    spend(subscription.credits_left)
  end

  private

  def spend(credits_left)
    done = 0
    failures_in_a_row = 0
    Rails.logger.info "[ElevenLabsCreditSpend] Starting with #{credits_left} credits left"

    while Time.current < @deadline && failures_in_a_row < MAX_FAILURES_IN_A_ROW
      record, estimate = next_candidate(credits_left)
      unless record
        Rails.logger.info "[ElevenLabsCreditSpend] Nothing left that fits #{credits_left} credits"
        break
      end

      begin
        transcribe(record)
        done += 1
        failures_in_a_row = 0
        credits_left -= estimate
        credits_left = @client.subscription.credits_left if (done % REFRESH_EVERY).zero?
      rescue ElevenLabs::Client::QuotaExceeded => e
        # The estimate was too low for this file; smaller ones may still fit.
        skip(record, e)
        failures_in_a_row += 1
        credits_left = @client.subscription.credits_left
      rescue StandardError => e
        skip(record, e)
        failures_in_a_row += 1
      end
    end

    Rails.logger.info "[ElevenLabsCreditSpend] Transcribed #{done} records, about #{credits_left} credits left"
  end

  def transcribe(record)
    response = @client.transcribe(audio_url: self.class.audio_url(record))
    json = ElevenLabs::TranscriptFormatter.new(response).to_json
    # Writes the column alone: the audio is already paid for, so a validation
    # failure elsewhere on a legacy record must not throw the transcript away.
    record.update_columns(transcription_json: json, updated_at: Time.current)
    Typesense::TypesenseJob.perform_later(record, "typesense_index!") if record.respond_to?(:typesense_index!)
  rescue StandardError
    if response
      Rails.logger.error "[ElevenLabsCreditSpend] #{record.class.name}##{record.id} was billed but not saved; " \
        "ElevenLabs transcription_id=#{response['transcription_id']}"
    end
    raise
  end

  # Remembered until the credits reset, so a file that keeps failing is not
  # retried (and possibly paid for again) every hour.
  def skip(record, error)
    Rails.logger.error "[ElevenLabsCreditSpend] Skipping #{record.class.name}##{record.id}: #{error.class}: #{error.message}"
    @skipped << "#{record.class.name}##{record.id}"
    Rails.cache.write(@skip_key, @skipped, expires_in: WINDOW + 1.day)
  end

  def next_candidate(credits_left)
    MODEL_ORDER.each do |klass|
      skipped_ids = @skipped.filter_map { |key| key.delete_prefix("#{klass.name}#").to_i if key.start_with?("#{klass.name}#") }
      self.class.candidates(klass).where.not(id: skipped_ids).limit(CANDIDATE_BATCH).each do |record|
        estimate = self.class.estimated_credits(record)
        return [ record, estimate ] if estimate <= credits_left
      end
    end
    nil
  end

  class << self
    # Also the order of the transcriptions API's `order=priority`.
    # reorder: Lesson's default scope would sort by position first.
    def candidates(klass)
      klass.published
        .where(transcription_json: [ nil, "" ])
        .joins(:final_audio_attachment)
        .includes(final_audio_attachment: :blob)
        .reorder(published_at: :desc, id: :desc)
    end

    def estimated_credits(record)
      blob = record.final_audio.blob
      seconds = [ record.try(:duration), blob.metadata["duration"] ].map(&:to_f).find(&:positive?) ||
        blob.byte_size.to_f / FALLBACK_BYTES_PER_SECOND
      (seconds.to_f * CREDITS_PER_AUDIO_SECOND).ceil
    end

    def audio_url(record)
      record.attachment_url(record.final_audio)
    end
  end
end
