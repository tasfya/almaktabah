# frozen_string_literal: true

require "down"

class AudioReplacementJob < ApplicationJob
  queue_as :default

  retry_on Down::Error, wait: :polynomially_longer, attempts: 3
  retry_on Down::TimeoutError, wait: 1.minute, attempts: 3
  discard_on ActiveRecord::RecordNotFound

  def perform(model_type, record_id, audio_url, line_number)
    start_time = Time.current
    record = model_type.constantize.find_by(id: record_id)

    if record.nil?
      Rails.logger.warn "[AudioReplacement] Line #{line_number}: #{model_type}##{record_id} not found, skipping"
      return
    end

    if audio_url.blank?
      Rails.logger.warn "[AudioReplacement] Line #{line_number}: #{model_type}##{record_id} '#{record.title}' has blank audio_url, skipping"
      return
    end

    # Mark as processing
    record.sync_processing!

    Rails.logger.info "[AudioReplacement] Line #{line_number}: Processing #{model_type}##{record_id} '#{record.title}'"

    # Purge existing attachments
    if record.audio.attached?
      Rails.logger.info "[AudioReplacement] Line #{line_number}: Purging audio for #{model_type}##{record_id} '#{record.title}'"
      record.audio.purge
    end

    if record.final_audio.attached?
      Rails.logger.info "[AudioReplacement] Line #{line_number}: Purging final_audio for #{model_type}##{record_id} '#{record.title}'"
      record.final_audio.purge
    end

    # Download fresh audio
    Rails.logger.info "[AudioReplacement] Line #{line_number}: Downloading audio for #{model_type}##{record_id} '#{record.title}' from #{audio_url}"

    download_start = Time.current
    tempfile = Down.download(
      audio_url,
      max_size: 500 * 1024 * 1024, # 500MB max
      read_timeout: 300, # 5 minutes
      open_timeout: 30
    )
    download_duration = Time.current - download_start

    file_size_mb = (tempfile.size / 1024.0 / 1024.0).round(2)
    Rails.logger.info "[AudioReplacement] Line #{line_number}: Downloaded #{file_size_mb}MB in #{download_duration.round(1)}s for #{model_type}##{record_id}"

    filename = generate_filename(record, audio_url)

    record.audio.attach(
      io: tempfile,
      filename: filename,
      content_type: "audio/mpeg"
    )

    # Mark as fixed
    record.update!(
      audio_sync_status: :audio_fixed,
      audio_verified_at: Time.current
    )

    total_duration = Time.current - start_time
    Rails.logger.info "[AudioReplacement] Line #{line_number}: ✓ Successfully replaced audio for #{model_type}##{record_id} '#{record.title}' (#{total_duration.round(1)}s total)"
  rescue Down::NotFound
    Rails.logger.warn "[AudioReplacement] Line #{line_number}: ✗ Audio not found (404) for #{model_type}##{record_id} '#{record&.title}': #{audio_url}"
    raise
  rescue => e
    Rails.logger.error "[AudioReplacement] Line #{line_number}: ✗ Failed for #{model_type}##{record_id} '#{record&.title}': #{e.class.name} - #{e.message}"
    Rails.logger.error "[AudioReplacement] Backtrace: #{e.backtrace.first(3).join(' | ')}"
    raise
  ensure
    if tempfile
      tempfile.close
      tempfile.unlink if tempfile.respond_to?(:unlink)
    end
  end

  private

  def generate_filename(record, url)
    base = case record
    when Lesson
      "#{record.position || record.id}"
    when Lecture
      record.title.parameterize.presence || record.id.to_s
    else
      record.id.to_s
    end

    extension = File.extname(URI.parse(url).path).presence || ".mp3"
    "#{base}#{extension}"
  end
end
