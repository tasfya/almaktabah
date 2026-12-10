# frozen_string_literal: true

# A transcript made from a recording that played twice covers both copies.
# Once the audio is trimmed to one copy, the transcript is cut at the same
# point (the trimmed blob's duration) so the text matches what plays.
#
# Segments have no word timings. A segment ending before the split is kept,
# one starting after it is dropped. One that straddles it is often the second
# copy's opening, timed a little early, or the first copy's last words run
# together with it: the words from the opening on are dropped. A straddler
# without the opening is dropped when it starts within OPENING_LEAD of the
# split, and otherwise kept with its end clipped: it holds the first copy's
# last words, whose end the transcriber stretched into the silence after them.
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
  OPENING_LEAD = 0.5
  OPENING_LETTERS = 12
  MIN_OPENING = 8
  # A straddler that opens with the opening is the second copy's only when it
  # starts this close to the split; earlier, it is a closing formula alike.
  OPENING_WINDOW = 3.0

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
    opening = letters(segments.first(3).map { _1["text"] }.join(" "))[0, OPENING_LETTERS]
    kept = []
    dropped = []
    segments.each do |segment|
      start = segment["start"].to_f
      if segment["end"].to_f <= split
        kept << segment
      elsif start >= split
        dropped << segment
      elsif (before = words_before_opening(segment["text"], opening)) && (before.any? || start >= split - OPENING_WINDOW)
        before.empty? ? dropped << segment : kept << segment.merge("end" => split.round(3), "text" => before.join(" "))
      elsif start >= split - OPENING_LEAD
        dropped << segment
      else
        kept << segment.merge("end" => split.round(3))
      end
    end
    [ kept, dropped ]
  end

  # The words of a straddling segment that come before the second copy's
  # opening, or nil when the opening is not in it. Transcribers spell the two
  # copies a little differently, so the match allows a quarter of the letters
  # to differ, or an eighth when the segment ends before the opening does. The
  # first letter must agree, so a closing «والسلام عليكم» is not taken for an
  # opening «السلام عليكم».
  def words_before_opening(text, opening)
    return if opening.length < MIN_OPENING

    words = text.to_s.split
    words.each_index do |i|
      rest = letters(words[i..].join(" "))[0, opening.length]
      next unless rest[0] == opening[0]

      allowed = rest.length == opening.length ? rest.length / 4 : (rest.length / 8 if rest.length >= MIN_OPENING)
      return words[0...i] if allowed && distance(rest, opening[0, rest.length]) <= allowed
    end
    nil
  end

  def letters(text)
    text.to_s.gsub(/[ً-ْٰ]/, "").tr("أإآٱ", "اااا").tr("ةى", "هي").gsub(/[^\p{L}\p{N}]/, "")
  end

  def distance(a, b)
    row = (0..b.length).to_a
    a.each_char.with_index(1) do |char, i|
      previous, row[0] = row[0], i
      b.each_char.with_index(1) do |other, j|
        previous, row[j] = row[j], [ row[j] + 1, row[j - 1] + 1, previous + (char == other ? 0 : 1) ].min
      end
    end
    row.last
  end

  def outcome(status, message, json = nil)
    Outcome.new(status:, message:, json:)
  end
end
