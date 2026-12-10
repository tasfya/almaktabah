# frozen_string_literal: true

require "open3"

# Replaces a final_audio that plays the recording twice with its first copy,
# or with its second one (keep: :second) when the first is cut short.
#
# The split comes from RepeatedAudioDetector, run beforehand on the same bytes:
# the record's final_audio must still be that blob, with that checksum. The
# first copy is cut without re-encoding and uploaded as a new blob under a new
# key. The original blob is never deleted or overwritten: it stays attached to
# the record as doubled_final_audio, so swapping back restores it.
#
# Modes: :dry_run cuts and checks only; :stage also uploads the cut, without
# serving it, so it can be listened to first; :apply serves the staged copy
# as is, and refuses a record that has none. restage: true makes :stage cut
# again, at a new split, over a copy that was staged but not served. A served
# cut is redone by reverting the record first (.revert), then staging again:
# a reverted cut never counts as staged, so it is never served again as is.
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

  MODES = %i[dry_run stage apply].freeze

  def initialize(record, blob_id:, checksum:, split:, mode: :dry_run, restage: false, keep: :first)
    raise ArgumentError, "unknown mode #{mode}" unless MODES.include?(mode)
    raise ArgumentError, "keep :first or :second, not #{keep}" unless %i[first second].include?(keep)

    @record = record
    @blob_id = blob_id.to_i
    @checksum = checksum
    @split = split.to_f
    @mode = mode
    @restage = restage
    @keep = keep
  end

  def call
    return outcome(:skipped, "already trimmed") if @record.doubled_final_audio.attached?

    blob = current_blob!
    old_duration = blob.metadata["duration"].to_f
    @total = old_duration
    staged = staged_copy(blob)

    if @mode == :apply
      raise Refused, "nothing staged" unless staged

      new_duration = staged.metadata["duration"].to_f
      old_duration = staged.metadata.fetch("source_duration", old_duration).to_f
      swap(blob, staged, new_duration)
      return outcome(:trimmed, "trimmed", old_blob_id: blob.id, new_blob_id: staged.id, old_duration:, new_duration:)
    end
    return outcome(:skipped, "already staged", old_blob_id: blob.id, new_blob_id: staged.id) if staged && @mode == :stage && !@restage

    blob.open(tmpdir: Rails.root.join("tmp")) do |source|
      Dir.mktmpdir("trim", Rails.root.join("tmp")) do |dir|
        trimmed = File.join(dir, "trimmed.mp3")
        if @decode
          @total = decoded_duration(source.path)
          raise Refused, "split #{@split} s is not half of #{@total.round(1)} s (decoded)" unless half?(@total)
          old_duration = @total
          @audio_bytes = audio_bytes(source.path, File.join(dir, "audio.mp3"))
        end
        cut(source.path, trimmed)
        new_duration = check!(trimmed, blob)
        return outcome(:planned, "would trim", old_blob_id: blob.id, old_duration:, new_duration:) if @mode == :dry_run

        new_blob = upload(blob, trimmed, new_duration)
        outcome(:staged, "staged #{new_blob.key}", old_blob_id: blob.id, new_blob_id: new_blob.id, old_duration:, new_duration:)
      end
    end
  rescue Refused => e
    outcome(:refused, e.message)
  end

  # Serves the doubled original again. The cut stays in storage, unattached:
  # its URL keeps working until a restage replaces it under the same key.
  def self.revert(record, blob_id:, dry_run: true)
    reverted = ActiveRecord::Base.transaction do
      doubled = record.doubled_final_audio_attachment or raise Refused, "not trimmed"
      raise Refused, "doubled_final_audio is blob #{doubled.blob_id}, not #{blob_id}" unless doubled.blob_id == blob_id.to_i

      served = (record.final_audio_attachment or raise Refused, "no final_audio").lock!
      unless served.blob.metadata["trimmed_from_blob_id"] == doubled.blob_id
        raise Refused, "final_audio blob #{served.blob_id} was not trimmed from #{doubled.blob_id}"
      end
      next served.blob_id if dry_run

      cut = served.blob
      cut.update!(metadata: cut.metadata.merge("reverted" => true))
      served.update!(blob_id: doubled.blob_id)
      doubled.delete
      changes = { updated_at: Time.current }
      changes[:duration] = doubled.blob.metadata["duration"].to_f.round if record.has_attribute?(:duration)
      record.update_columns(changes)
      cut.id
    end
    return revert_outcome(:planned, "would revert", reverted, blob_id) if dry_run

    record.reload
    Typesense::TypesenseJob.perform_later(record, "typesense_index!") if record.respond_to?(:typesense_index!)
    revert_outcome(:reverted, "reverted", reverted, blob_id)
  rescue Refused => e
    revert_outcome(:refused, e.message, nil, nil)
  end

  def self.revert_outcome(status, message, from, to)
    Outcome.new(status:, message:, old_blob_id: from, new_blob_id: to&.to_i, old_duration: nil, new_duration: nil)
  end
  private_class_method :revert_outcome

  def self.new_key(key) = "#{key.delete_suffix(File.extname(key))}.single#{File.extname(key).presence || '.mp3'}"

  private

  def current_blob!
    raise Refused, "no final_audio" unless @record.final_audio.attached?

    blob = @record.final_audio.blob
    raise Refused, "final_audio is blob #{blob.id}, not #{@blob_id}" unless blob.id == @blob_id
    raise Refused, "blob #{blob.id} checksum changed" unless blob.checksum == @checksum
    # A VBR file without a Xing header, or one never analyzed, has a wrong or
    # missing header duration: the stage step then measures it by decoding.
    duration = blob.metadata["duration"].to_f
    # A second copy is always measured by decoding: only that shows its opening is all there.
    @decode = @keep == :second || !(duration.positive? && half?(duration))

    blob
  end

  def half?(duration) = (@split / duration).between?(*HALF)

  def decoded_duration(path)
    _out, err, status = Open3.capture3("ffmpeg", "-nostdin", "-i", path, "-map", "0:a", "-f", "null", "-")
    time = err.scan(/time=(\d+):(\d+):(\d+\.\d+)/).last
    raise Refused, "could not decode #{File.basename(path)}" unless status.success? && time

    time.map(&:to_f).then { |h, m, sec| h * 3600 + m * 60 + sec }
  end

  # The size check needs the bitrate of the audio alone, without cover art and tags.
  def audio_bytes(source, target)
    _out, err, status = Open3.capture3("ffmpeg", "-v", "error", "-nostdin", "-y", "-i", source, "-map", "0:a", "-c", "copy", target)
    raise Refused, "ffmpeg failed: #{err.lines.first}" unless status.success?

    File.size(target)
  end

  def cut(source, target)
    _out, err, status = copy_cut(source, target)
    # A JPEG cover tagged as PNG cannot be probed; reading it as JPEG keeps it.
    _out, err, status = copy_cut(source, target, "-c:v", "mjpeg") if !status.success? && err.include?("Invalid PNG signature 0xFFD8")
    raise Refused, "ffmpeg failed: #{err.lines.grep_v(/BOM|comment frame/).first}" unless status.success?
  end

  def copy_cut(source, target, *input_options)
    at = format("%.3f", @split)
    # The second copy is sought on the input: a seek on the output would drop
    # the cover, whose only packet comes before the split. Its Xing header is
    # left out: ffmpeg writes one declaring a start skip of 4096 samples, which
    # decoders honour by dropping the opening half second.
    seek, output = @keep == :first ? [ [], [ "-t", at ] ] : [ [ "-ss", at ], [ "-write_xing", "0" ] ]
    Open3.capture3("ffmpeg", "-v", "error", "-nostdin", "-y", *input_options, *seek, "-i", source,
                   "-map", "0", *output, "-c", "copy", target)
  end

  # The cut must be one copy long, by its header and by its size: it holds at
  # least one copy of audio, and the original holds one more.
  def check!(path, blob)
    expected = @keep == :first ? @split : @total - @split
    duration = @decode ? decoded_duration(path) : FFMPEG::Movie.new(path).duration.to_f
    # A second copy ends where the original does, so its decoded length shows
    # where it starts: on the split, or up to two frames before it.
    allowed = @keep == :first ? (-DURATION_TOLERANCE..DURATION_TOLERANCE) : (-0.05..0.15)
    unless allowed.cover?(duration - expected)
      raise Refused, "trimmed file is #{duration.round(2)} s, expected #{expected.round(2)} s"
    end
    # Without a Xing header, players estimate a VBR file's length from its first frame.
    if @keep == :second && ((header = FFMPEG::Movie.new(path).duration.to_f) - duration).abs > DURATION_TOLERANCE
      raise Refused, "trimmed file plays #{duration.round(2)} s but its header says #{header.round(2)} s (VBR)"
    end

    bit_rate = @decode ? (@audio_bytes * 8 / @total) : blob.metadata["bit_rate"].to_i
    if bit_rate.positive?
      copy = bit_rate / 8.0 * [ expected, @split ].min * (1 - SIZE_TOLERANCE)
      size = File.size(path)
      raise Refused, "trimmed file is #{size} bytes, less than one copy (#{copy.round})" if size < copy
      raise Refused, "trimmed file is #{size} bytes, more than the original minus one copy" if size > blob.byte_size - copy
    end

    duration
  end

  def upload(blob, path, duration)
    key = self.class.new_key(blob.key)
    if (taken = ActiveStorage::Blob.find_by(key:))
      # An upload that failed leaves its blob row without a file behind.
      raise Refused, "key #{key} is already taken" unless own_copy?(taken, blob)

      taken.purge
    end

    File.open(path, "rb") do |io|
      ActiveStorage::Blob.create_and_upload!(
        io:, key:, filename: blob.filename.to_s, content_type: "audio/mpeg",
        service_name: blob.service_name, identify: false,
        metadata: blob.metadata.slice("bit_rate", "sample_rate").merge(
          "identified" => true, "analyzed" => true, "duration" => duration, "trimmed_from_blob_id" => blob.id
        ).merge(@decode ? { "source_duration" => @total } : {})
      )
    end
  end

  # A cut uploaded earlier for this blob by :stage, and still not served.
  def staged_copy(blob)
    copy = ActiveStorage::Blob.find_by(key: self.class.new_key(blob.key))
    copy if copy && own_copy?(copy, blob) && !copy.metadata["reverted"] && copy.service.exist?(copy.key)
  end

  def own_copy?(copy, blob) = copy.metadata["trimmed_from_blob_id"] == blob.id && copy.attachments.none?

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
    # Search results carry the audio URL; update_columns skipped the reindex.
    Typesense::TypesenseJob.perform_later(@record, "typesense_index!") if @record.respond_to?(:typesense_index!)
  end

  def outcome(status, message, old_blob_id: nil, new_blob_id: nil, old_duration: nil, new_duration: nil)
    Outcome.new(status:, message:, old_blob_id:, new_blob_id:, old_duration:, new_duration:)
  end
end
