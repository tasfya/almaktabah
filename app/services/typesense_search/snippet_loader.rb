# frozen_string_literal: true

module TypesenseSearch
  # Gives a hit matched only through its body or transcript a highlighted
  # passage around the match. Hits carry their body text, except lectures,
  # whose sermon text and transcript are too big to return with every search:
  # those are read from the database for the page's hits only.
  class SnippetLoader
    def initialize(hits, highlighter)
      @hits = hits
      @highlighter = highlighter
    end

    def call
      return @hits if @highlighter.nil?

      pending = @hits.reject { |hit| matched_in_summary?(hit) }
      lectures = lecture_texts(pending.select { |hit| hit.content_type == "lecture" }.map(&:id))

      pending.each do |hit|
        texts = hit.content_type == "lecture" ? lectures.fetch(hit.id.to_s, []) : [ hit.body_text ]
        hit.snippet = texts.lazy.filter_map { |text| @highlighter.snippet(text) }.first
      end
      @hits
    end

    private

    def matched_in_summary?(hit)
      [ hit.title, hit.summary_text, hit.scholar_name ].any? { |text| @highlighter.match?(text) }
    end

    def lecture_texts(ids)
      return {} if ids.empty?

      Lecture.where(id: ids).with_rich_text_content.to_h do |lecture|
        transcript = lecture.transcription_segments.map { |s| s[:text] }.join(" ")
        [ lecture.id.to_s, [ lecture.content.to_plain_text, transcript ].compact_blank ]
      end
    end
  end
end
