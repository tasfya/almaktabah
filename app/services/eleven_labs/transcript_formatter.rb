module ElevenLabs
  # Turns ElevenLabs' word-level response into the segment format the player
  # and TranscriptionConcern read (the same shape Groq and Whisper produce).
  # Word timings are dropped: they would multiply the stored JSON several times.
  class TranscriptFormatter
    SENTENCE_END = /[.!?؟]\z/
    MIN_SENTENCE_SECONDS = 2.0
    MAX_SEGMENT_SECONDS = 15.0
    PAUSE_SECONDS = 1.0

    def initialize(response)
      @response = response
    end

    def to_json(*)
      {
        text: @response.fetch("text").strip,
        segments: segments,
        language: @response["language_code"],
        duration: @response["audio_duration_secs"],
        provider: "elevenlabs",
        model: Client::MODEL_ID,
        transcription_id: @response["transcription_id"]
      }.to_json
    end

    def segments
      words = Array(@response["words"]).select { |w| w["type"] == "word" }
      groups = []
      current = []

      words.each_with_index do |word, i|
        current << word
        nxt = words[i + 1]
        next if nxt && !segment_ends?(current, nxt)

        groups << current
        current = []
      end

      groups.map do |group|
        {
          start: group.first["start"].to_f.round(3),
          end: group.last["end"].to_f.round(3),
          text: group.map { |w| w["text"].strip }.join(" ")
        }
      end
    end

    private

    def segment_ends?(current, nxt)
      last = current.last
      length = last["end"].to_f - current.first["start"].to_f

      nxt["start"].to_f - last["end"].to_f >= PAUSE_SECONDS ||
        length >= MAX_SEGMENT_SECONDS ||
        (last["text"].strip.match?(SENTENCE_END) && length >= MIN_SENTENCE_SECONDS)
    end
  end
end
