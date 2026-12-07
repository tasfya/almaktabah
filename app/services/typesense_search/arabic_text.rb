# frozen_string_literal: true

module TypesenseSearch
  # Arabic spelling normalisation and light stemming, shared by indexing (the
  # *_stem fields), querying, result highlighting and the "did you mean" hint,
  # so a word always reduces to the same form on both sides.
  #
  # Typesense's own `ar` locale keeps tashkeel and treats أ/ا and ة/ه as
  # different letters, and its Snowball stemmer is inconsistent on Arabic
  # (الصلاه and والصلاة don't meet الصلاة), so the work happens here.
  module ArabicText
    TASHKEEL = /[ؐ-ًؚ-ٰٟۖ-ۜ۟-۪ۨ-ۭ]/
    TATWEEL = "ـ"
    LETTER_MAP = { "أ" => "ا", "إ" => "ا", "آ" => "ا", "ٱ" => "ا", "ة" => "ه", "ى" => "ي" }.freeze
    LETTERS = LETTER_MAP.keys.join.freeze
    WORD = /[\p{L}\p{M}\p{N}ـ]+/

    # Only the article and the particles fused to it are stripped. A lone
    # و / ف / ب / ل is often a root letter (وسائل, بخاري, فتاوى), and stripping it
    # on one side but not the other would split a word from its own article form.
    # A fused particle needs three letters left: with two, و/ب/ف/ك + ال is more
    # often part of the word than a prefix.
    ARTICLE_PREFIXES = { "وال" => 3, "فال" => 3, "بال" => 3, "كال" => 3, "لل" => 3, "ال" => 2 }.freeze
    ALLAH_FORMS = %w[الله لله والله فالله بالله تالله].freeze
    # Words that start like the article but aren't it (after normalisation).
    UNSTRIPPED = %w[اللهم الان الذي التي الذين اللذان اللتان اللذين اللتين اللاتي اللائي اللواتي].freeze

    module_function

    def normalize(text)
      text.to_s.gsub(TASHKEEL, "").delete(TATWEEL).tr(LETTERS, LETTER_MAP.values.join)
    end

    def tokens(text)
      normalize(text).scan(WORD)
    end

    def stem_word(word)
      word = normalize(word).downcase
      return "الله" if ALLAH_FORMS.include?(word)
      return word if UNSTRIPPED.include?(word)

      prefix, = ARTICLE_PREFIXES.find { |p, rest| word.start_with?(p) && word.length - p.length >= rest }
      prefix ? word.delete_prefix(prefix) : word
    end

    # The indexed form of a text: one stem per word, in order, so phrase
    # proximity still counts.
    def stem(text)
      tokens(text).map { |w| stem_word(w) }.join(" ")
    end

    def query_stems(query)
      tokens(query).map { |w| stem_word(w) }.uniq
    end

    # A word's stem with synonyms (ابن/بن) folded into one form, for matching
    # in the app as Typesense matches at query time. The index keeps `stem`.
    def match_word(word)
      stem = stem_word(word)
      Schema::SYNONYM_FORMS.fetch(stem, stem)
    end

    def match_stems(query)
      tokens(query).map { |w| match_word(w) }.uniq
    end
  end
end
