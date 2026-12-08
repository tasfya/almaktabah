# frozen_string_literal: true

# Deletes what a trimmed record no longer serves: the doubled final_audio kept
# as doubled_final_audio (R2), and the original upload in audio (hachico),
# which holds the same doubled recording.
#
# Only once the trimmed copy has been served long enough for cached pages
# (cached for a week) to point at it, and only for blobs the caller confirmed
# are in the media backup. The served blob's metadata keeps their keys and
# checksums, to find them in the backup.
class DoubledAudioPurger
  class Refused < StandardError; end

  GRACE = 8.days
  MIN_GRACE = 7.days

  Outcome = Data.define(:status, :message, :keys)

  # Trimmed records whose grace period is over, oldest first.
  def self.eligible(klass, grace: GRACE)
    klass.joins(:doubled_final_audio_attachment)
         .where(active_storage_attachments: { created_at: ..grace.ago })
         .order("active_storage_attachments.created_at")
  end

  def initialize(record, doubled_blob_id:, audio_blob_id: nil, grace: GRACE, dry_run: true)
    @record = record
    @doubled_blob_id = doubled_blob_id.to_i
    @audio_blob_id = audio_blob_id.presence&.to_i
    @grace = [ grace, MIN_GRACE ].max
    @dry_run = dry_run
  end

  def call
    doubled = doubled_attachment!
    served = served_blob!(doubled.blob)
    audio = audio_attachment!
    doomed = [ doubled.blob, audio&.blob ].compact
    keys = doomed.map { |b| "#{b.service_name}:#{b.key}" }
    return outcome(:planned, "would delete #{doomed.size}", keys) if @dry_run

    reindex!
    served.update!(metadata: served.metadata.merge(
      "doubled_key" => doubled.blob.key, "doubled_checksum" => doubled.blob.checksum,
      "original_audio_key" => audio&.blob&.key, "original_audio_checksum" => audio&.blob&.checksum
    ).compact)
    # Files first: deleting a missing file is a no-op, so a failed run can be
    # repeated until the rows go too. Rows go without callbacks, since
    # Attachment#purge would touch the record.
    doomed.each { |blob| blob.service.delete(blob.key) }
    ActiveRecord::Base.transaction do
      ActiveStorage::Attachment.where(id: [ doubled.id, audio&.id ].compact).delete_all
      ActiveStorage::Blob.where(id: doomed.map(&:id)).delete_all
    end
    left = doomed.select { |blob| blob.service.exist?(blob.key) }
    raise Refused, "still in storage: #{left.map(&:key).join(', ')}" if left.any?

    outcome(:purged, "deleted #{doomed.size}", keys)
  rescue Refused => e
    outcome(:refused, e.message, [])
  end

  private

  def doubled_attachment!
    attachment = @record.doubled_final_audio_attachment
    raise Refused, "nothing doubled kept" unless attachment
    raise Refused, "doubled_final_audio is blob #{attachment.blob_id}, not #{@doubled_blob_id}" unless attachment.blob_id == @doubled_blob_id
    raise Refused, "served for less than #{@grace.inspect}" if attachment.created_at > @grace.ago

    unshared!(attachment)
  end

  def served_blob!(doubled)
    raise Refused, "no final_audio" unless @record.final_audio.attached?

    served = @record.final_audio.blob
    raise Refused, "final_audio was not trimmed from blob #{doubled.id}" unless served.metadata["trimmed_from_blob_id"] == doubled.id
    raise Refused, "trimmed copy missing from storage" unless served.service.exist?(served.key)

    served
  end

  def audio_attachment!
    attachment = @record.audio_attachment
    return if attachment.nil? && @audio_blob_id.nil?
    raise Refused, "audio is blob #{attachment&.blob_id.inspect}, not #{@audio_blob_id.inspect}" unless attachment&.blob_id == @audio_blob_id

    unshared!(attachment)
  end

  def unshared!(attachment)
    raise Refused, "blob #{attachment.blob_id} is also attached elsewhere" if attachment.blob.attachments.where.not(id: attachment.id).exists?

    attachment
  end

  # Search results carry the audio URL: they must point at the served file
  # before the doubled one disappears.
  def reindex!
    @record.typesense_index! if @record.respond_to?(:typesense_index!)
  rescue StandardError => e
    raise Refused, "reindex failed: #{e.message.lines.first}"
  end

  def outcome(status, message, keys) = Outcome.new(status:, message:, keys:)
end
