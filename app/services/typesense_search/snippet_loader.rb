# frozen_string_literal: true

module TypesenseSearch
  # Gives a hit matched only through its body or transcript a highlighted
  # passage around the match. Hits carry their body text, but not
  # transcripts (nor a lecture's sermon text), which are too big to return
  # with every search: those are read from the database for the page's hits
  # only.
  class SnippetLoader
    def initialize(hits, highlighter)
      @hits = hits
      @highlighter = highlighter
    end

    def call
      return @hits if @highlighter.nil?

      pending = @hits.reject { |hit| matched_in_summary?(hit) }
      lectures = lecture_texts(ids_of(pending, "lecture"))
      fatwas = fatwa_transcripts(ids_of(pending, "fatwa"))

      pending.each do |hit|
        texts = case hit.content_type
        when "lecture" then lectures.fetch(hit.id.to_s, [])
        when "fatwa" then [ hit.body_text, fatwas[hit.id.to_s] ].compact_blank
        else [ hit.body_text ]
        end
        hit.snippet = texts.lazy.filter_map { |text| @highlighter.snippet(text) }.first
      end
      @hits
    end

    private

    def matched_in_summary?(hit)
      [ hit.title, hit.summary_text, hit.scholar_name ].any? { |text| @highlighter.match?(text) }
    end

    def ids_of(hits, content_type)
      hits.select { |hit| hit.content_type == content_type }.map(&:id)
    end

    def lecture_texts(ids)
      return {} if ids.empty?

      Lecture.where(id: ids).with_rich_text_content.to_h do |lecture|
        transcript = lecture.transcription_segments.map { |s| s[:text] }.join(" ")
        [ lecture.id.to_s, [ lecture.content.to_plain_text, transcript ].compact_blank ]
      end
    end

    def fatwa_transcripts(ids)
      return {} if ids.empty?

      Fatwa.where(id: ids).select(:id, :transcription_json).to_h do |fatwa|
        [ fatwa.id.to_s, fatwa.transcription_segments.map { |s| s[:text] }.join(" ") ]
      end
    end
  end
end
