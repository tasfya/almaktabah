module TranscriptHelper
  PARAGRAPH_MIN = 300
  PARAGRAPH_MAX = 600

  # Automatic transcripts come as one long run of text with almost no
  # punctuation. Their timed segments give the paragraph breaks: a paragraph
  # ends at the first pause once it reaches PARAGRAPH_MIN characters, and
  # takes no further segment once it reaches PARAGRAPH_MAX. Without segments
  # the text is cut between words.
  def transcript_paragraphs(transcription)
    segments = Array(transcription["segments"]).filter_map do |segment|
      text = segment["text"].to_s.strip
      [ text, segment["start"].to_f, segment["end"].to_f ] if text.present?
    end
    pieces = segments.presence || transcription["text"].to_s.split.map { |word| [ word, nil, nil ] }

    paragraphs = [ [] ]
    length = 0
    previous_end = nil
    pieces.each do |text, start, finish|
      paused = previous_end && start && start > previous_end
      if length >= PARAGRAPH_MAX || (length >= PARAGRAPH_MIN && (paused || start.nil?))
        paragraphs << []
        length = 0
      end
      paragraphs.last << text
      length += text.length + 1
      previous_end = finish
    end
    paragraphs.map { |words| words.join(" ") }.reject(&:empty?)
  end
end
