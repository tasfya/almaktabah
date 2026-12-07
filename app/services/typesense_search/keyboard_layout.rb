# frozen_string_literal: true

module TypesenseSearch
  # Arabic typed while the keyboard was on an English layout comes out as
  # Latin letters ("hgwghm" for "الصلاة"). Maps each key back to the Arabic
  # letter on the same key of the standard Arabic layout.
  module KeyboardLayout
    KEYS = {
      "q" => "ض", "w" => "ص", "e" => "ث", "r" => "ق", "t" => "ف", "y" => "غ", "u" => "ع",
      "i" => "ه", "o" => "خ", "p" => "ح", "[" => "ج", "]" => "د",
      "a" => "ش", "s" => "س", "d" => "ي", "f" => "ب", "g" => "ل", "h" => "ا", "j" => "ت",
      "k" => "ن", "l" => "م", ";" => "ك", "'" => "ط",
      "z" => "ئ", "x" => "ء", "c" => "ؤ", "v" => "ر", "b" => "لا", "n" => "ى", "m" => "ة",
      "," => "و", "." => "ز", "/" => "ظ", "`" => "ذ"
    }.freeze

    module_function

    # nil unless the query is Latin letters only (no Arabic to keep).
    def to_arabic(query)
      text = query.to_s.strip.downcase
      return unless text.match?(/[a-z]/) && !text.match?(/\p{Arabic}/)

      text.chars.map { |char| KEYS.fetch(char, char) }.join
    end
  end
end
