# frozen_string_literal: true

# A transcript made from a recording that played twice covers both copies.
# Once the audio is trimmed to one copy, the transcript is cut at the same
# point (the trimmed blob's duration) so the text matches what plays.
#
# Segments have no word timings. A segment ending before the split is kept,
# one starting after it is dropped. One that straddles it is usually the
# second copy's opening, timed a little early: it is dropped when most of it
# lies after the split or it opens with the recording's first words, and kept
# with its end clipped otherwise.
class TranscriptCutter
  Outcome = Data.define(:status, :message, :json)

  # A transcript covering up to SINGLE × the split covers one copy; one from
  # DOUBLED to MAX_DOUBLED × covers both. Anything else is held.
  SINGLE = 1.05
  DOUBLED = 1.5
  MAX_DOUBLED = 2.2
  # The kept copy should carry at least half the text of the dropped one. A
  # transcriber that skipped most of the second copy leaves little to drop,
  # which is fine; a short kept part means the timeline may not match.
  MIN_KEPT = 0.5

  def self.call(record, dry_run: true)
    new(record).call(dry_run:)
  end

  def initialize(record)
    @record = record
  end

  def call(dry_run:)
    return outcome(:skipped, "no transcript") if @record.transcription_json.blank?

    transcription = JSON.parse(@record.transcription_json)
    blob = @record.final_audio.attached? && @record.final_audio.blob
    trimmed = blob && blob.metadata["trimmed_from_blob_id"]
    if transcription["cut_at"]
      return outcome(:skipped, "already cut") if trimmed && transcription["cut_from_blob_id"] == blob.id
      return outcome(:held, "cut at #{transcription['cut_at']} s for blob #{transcription['cut_from_blob_id']}, the audio has changed since")
    end
    return outcome(:skipped, "no trimmed audio") unless trimmed

    split = blob.metadata["duration"].to_f
    return outcome(:held, "trimmed blob has no duration") unless split.positive?

    segments = Array(transcription["segments"])
    return outcome(:held, "no segments") if segments.empty?

    covered = (transcription["duration"] || segments.map { _1["end"].to_f }.max).to_f
    return outcome(:skipped, "already one copy (#{covered.round(1)} s for #{split.round(1)} s)") if covered.between?(split * 0.5, split * SINGLE)
    return outcome(:held, "covers #{covered.round(1)} s, not two copies of #{split.round(1)} s") unless covered.between?(split * DOUBLED, split * MAX_DOUBLED)

    kept, dropped = cut(segments, split)
    ratio = kept.sum { _1["text"].to_s.length }.fdiv([ dropped.sum { _1["text"].to_s.length }, 1 ].max)
    detail = "#{segments.size} -> #{kept.size} segments, kept/dropped text #{ratio.round(2)}"
    return outcome(:held, "kept part too short: #{detail}") if kept.empty? || ratio < MIN_KEPT

    json = transcription.merge(
      "text" => kept.map { _1["text"].to_s.strip }.reject(&:empty?).join(" "),
      "segments" => kept,
      "duration" => split.round(3),
      "cut_at" => split.round(3),
      "cut_from_blob_id" => blob.id
    ).to_json
    return outcome(:planned, detail, json) if dry_run

    @record.update_columns(transcription_json: json, updated_at: Time.current)
    Typesense::TypesenseJob.perform_later(@record, "typesense_index!") if @record.respond_to?(:typesense_index!)
    outcome(:cut, detail, json)
  rescue JSON::ParserError
    outcome(:held, "transcript is not valid JSON")
  end

  private

  def cut(segments, split)
    opening = words(segments.first["text"]).first(3)
    kept = []
    dropped = []
    segments.each do |segment|
      start = segment["start"].to_f
      finish = segment["end"].to_f
      if finish <= split
        kept << segment
      elsif start >= split || (start + finish) / 2 >= split || (opening.any? && words(segment["text"]).first(opening.size) == opening)
        dropped << segment
      else
        kept << segment.merge("end" => split.round(3))
      end
    end
    [ kept, dropped ]
  end

  def words(text)
    text.to_s.gsub(/[^\p{L}\p{N}\s]/, "").split
  end

  def outcome(status, message, json = nil)
    Outcome.new(status:, message:, json:)
  end
end
