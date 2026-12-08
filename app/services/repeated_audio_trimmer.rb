# frozen_string_literal: true

require "open3"

# Replaces a final_audio that plays the recording twice with its first copy.
#
# The split comes from RepeatedAudioDetector, run beforehand on the same bytes:
# the record's final_audio must still be that blob, with that checksum. The
# first copy is cut without re-encoding and uploaded as a new blob under a new
# key. The original blob is never deleted or overwritten: it stays attached to
# the record as doubled_final_audio, so swapping back restores it.
class RepeatedAudioTrimmer
  class Refused < StandardError; end

  # A stream copy cuts on MP3 frame boundaries (up to ~0.1 s at these rates).
  DURATION_TOLERANCE = 0.5
  # Audio bytes are bitrate x duration within this margin; cover art and tags
  # come on top, so they are not part of the estimate.
  SIZE_TOLERANCE = 0.05
  # The detector only reports a repeat whose copies are within 3 % of each other.
  HALF = [ 0.47, 0.53 ].freeze

  Outcome = Data.define(:status, :message, :old_blob_id, :new_blob_id, :old_duration, :new_duration)

  def initialize(record, blob_id:, checksum:, split:, dry_run: true)
    @record = record
    @blob_id = blob_id.to_i
    @checksum = checksum
    @split = split.to_f
    @dry_run = dry_run
  end

  def call
    return outcome(:skipped, "already trimmed") if @record.doubled_final_audio.attached?

    blob = current_blob!
    old_duration = blob.metadata["duration"].to_f

    blob.open(tmpdir: Rails.root.join("tmp")) do |source|
      Dir.mktmpdir("trim", Rails.root.join("tmp")) do |dir|
        trimmed = File.join(dir, "trimmed.mp3")
        cut(source.path, trimmed)
        new_duration = check!(trimmed, blob)
        return outcome(:planned, "would trim", old_blob_id: blob.id, old_duration:, new_duration:) if @dry_run

        new_blob = upload(blob, trimmed, new_duration)
        begin
          swap(blob, new_blob, new_duration)
        rescue StandardError
          new_blob.purge
          raise
        end
        outcome(:trimmed, "trimmed", old_blob_id: blob.id, new_blob_id: new_blob.id, old_duration:, new_duration:)
      end
    end
  rescue Refused => e
    outcome(:refused, e.message)
  end

  def self.new_key(key) = "#{key.delete_suffix(File.extname(key))}.single#{File.extname(key).presence || '.mp3'}"

  private

  def current_blob!
    raise Refused, "no final_audio" unless @record.final_audio.attached?

    blob = @record.final_audio.blob
    raise Refused, "final_audio is blob #{blob.id}, not #{@blob_id}" unless blob.id == @blob_id
    raise Refused, "blob #{blob.id} checksum changed" unless blob.checksum == @checksum
    duration = blob.metadata["duration"].to_f
    unless duration.positive? && (@split / duration).between?(*HALF)
      raise Refused, "split #{@split} s is not half of #{duration} s"
    end

    blob
  end

  def cut(source, target)
    _out, err, status = Open3.capture3("ffmpeg", "-v", "error", "-nostdin", "-y", "-i", source,
                                       "-map", "0", "-t", format("%.3f", @split), "-c", "copy", target)
    raise Refused, "ffmpeg failed: #{err.lines.first}" unless status.success?
  end

  # The cut must be one copy long, by its header and by its size: it holds at
  # least one copy of audio, and the original holds one more.
  def check!(path, blob)
    duration = FFMPEG::Movie.new(path).duration.to_f
    unless (duration - @split).abs <= DURATION_TOLERANCE
      raise Refused, "trimmed file is #{duration.round(2)} s, expected #{@split.round(2)} s"
    end

    bit_rate = blob.metadata["bit_rate"].to_i
    if bit_rate.positive?
      copy = bit_rate / 8.0 * @split * (1 - SIZE_TOLERANCE)
      size = File.size(path)
      raise Refused, "trimmed file is #{size} bytes, less than one copy (#{copy.round})" if size < copy
      raise Refused, "trimmed file is #{size} bytes, more than the original minus one copy" if size > blob.byte_size - copy
    end

    duration
  end

  def upload(blob, path, duration)
    key = self.class.new_key(blob.key)
    if (taken = ActiveStorage::Blob.find_by(key:))
      # A run that stopped between upload and swap leaves its own copy behind.
      leftover = taken.metadata["trimmed_from_blob_id"] == blob.id && taken.attachments.none?
      raise Refused, "key #{key} is already taken" unless leftover

      taken.purge
    end

    File.open(path, "rb") do |io|
      ActiveStorage::Blob.create_and_upload!(
        io:, key:, filename: blob.filename.to_s, content_type: "audio/mpeg",
        service_name: blob.service_name, identify: false,
        metadata: blob.metadata.slice("bit_rate", "sample_rate").merge(
          "identified" => true, "analyzed" => true, "duration" => duration, "trimmed_from_blob_id" => blob.id
        )
      )
    end
  end

  # Attachment rows are changed directly: attach would save the record and
  # run its callbacks, and replacing a has_one_attached purges the old blob.
  def swap(old_blob, new_blob, duration)
    ActiveRecord::Base.transaction do
      attachment = @record.final_audio_attachment.lock!
      raise Refused, "final_audio changed during the trim" unless attachment.blob_id == old_blob.id

      attachment.update!(blob: new_blob)
      ActiveStorage::Attachment.create!(record: @record, name: "doubled_final_audio", blob: old_blob)
      changes = { updated_at: Time.current }
      changes[:duration] = duration.round if @record.has_attribute?(:duration)
      @record.update_columns(changes)
    end
    @record.reload
  end

  def outcome(status, message, old_blob_id: nil, new_blob_id: nil, old_duration: nil, new_duration: nil)
    Outcome.new(status:, message:, old_blob_id:, new_blob_id:, old_duration:, new_duration:)
  end
end
