# frozen_string_literal: true

module TypesenseSearch
  # Marks the words of a stored text that the query matched, comparing stems
  # the way the index does. Typesense's own highlights come from the *_stem
  # fields, which aren't presentable, so results are highlighted here from the
  # original text.
  class Highlighter
    SPLIT = /(#{ArabicText::WORD})/

    def initialize(query)
      @stems = ArabicText.match_stems(query)
      # Typesense prefix-matches the last query word as typed (search as you
      # type); its synonyms only match whole words.
      last = ArabicText.stem_word(ArabicText.tokens(query).last.to_s)
      @prefix = last if query.to_s.match?(/[\p{L}\p{N}]\z/) && last.length >= 2
    end

    def match?(text)
      ArabicText.tokens(text).any? { |word| matches_word?(word) }
    end

    # The whole text, HTML-escaped, with matched words in <mark>.
    def mark(text)
      parts(text.to_s).map { |part, matched| matched ? "<mark>#{escape(part)}</mark>" : escape(part) }.join
    end

    # A window of the text around the first matched word, or nil when nothing
    # in it matches.
    def snippet(text, before: 12, after: 24)
      words = text.to_s.split(/\s+/).reject(&:empty?)
      first = words.index { |w| ArabicText.tokens(w).any? { |t| matches_word?(t) } }
      return if first.nil?

      from = [ first - before, 0 ].max
      to = [ first + after, words.length - 1 ].min
      body = mark(words[from..to].join(" "))
      "#{'… ' if from.positive?}#{body}#{' …' if to < words.length - 1}"
    end

    private

    def parts(text)
      text.split(SPLIT).reject(&:empty?).map { |part| [ part, part.match?(SPLIT) && matches_word?(part) ] }
    end

    def matches_word?(word)
      return false if @stems.empty?

      @stems.include?(ArabicText.match_word(word)) || (@prefix && ArabicText.stem_word(word).start_with?(@prefix))
    end

    def escape(text)
      ERB::Util.html_escape(text)
    end
  end
end
