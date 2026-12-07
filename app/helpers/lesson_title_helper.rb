module LessonTitleHelper
  SEPARATOR = /\s*\|\s*|\s+[-–]\s+|\s+[-–](?=\d)/
  HONORIFIC = /(?:\s*-?\s*(?:حفظه|رحمه|وفقه)\s+الله(?:\s+تعالى)?\s*-?)?/
  SHEIKH_TITLE = /(?:ل?فضيلة\s+)?(?:لل|ال)شيخ\s*[.:]?\s*/
  WORK_PREFIX = /(?:(?:شرح|التعليق\s+على)\s+)?/
  EDGES = /\A[\s.\-–ـ|_:]+|[\s.\-–|_:]+\z/
  LETTER_VARIANTS = { "ا" => "[اأإآ]", "أ" => "[اأإآ]", "إ" => "[اأإآ]", "آ" => "[اأإآ]",
                      "ة" => "[ةه]", "ه" => "[ةه]", "ى" => "[ىي]", "ي" => "[ىي]" }.freeze
  TASHKEEL = "[\u064B-\u0652]*".freeze

  # Inside a series a lesson row needs only what tells it apart: imported
  # titles often repeat the series title and the name of the sheikh around it.
  # Only the display changes; stored titles and URLs stay as they are.
  def lesson_display_title(lesson)
    title = lesson.title.to_s.squish
    series = lesson.series
    return title unless series

    text = title.sub(/\A\d+\s*\.\s*/, "")
    scholar_names(series.scholar).each do |name|
      text = text.gsub(/(?:#{SHEIKH_TITLE.source})?#{loose(name)}#{HONORIFIC.source}/, " ")
    end
    series_titles(series).each do |series_title|
      pattern = "#{WORK_PREFIX.source}#{loose(series_title).source}#{HONORIFIC.source}"
      text = text.sub(/\A\s*#{pattern}/, " ").sub(/#{pattern}[\s|\-–]*\z/, " ")
    end

    parts = text.split(SEPARATOR).map { |part| part.gsub(EDGES, "") }
    parts = parts.reject { |part| part.empty? || repeats_series_title?(part, series) }
    short = parts.join(" - ").sub(/\s+(?:من|في)\z/, "").gsub(EDGES, "").squish
    short.match?(/\p{L}/) ? short : title
  end

  def lesson_duration_label(seconds)
    return if seconds.to_i <= 0

    hours, rest = seconds.to_i.divmod(3600)
    minutes, secs = rest.divmod(60)
    hours.positive? ? format("%d:%02d:%02d", hours, minutes, secs) : format("%d:%02d", minutes, secs)
  end

  private

  def scholar_names(scholar)
    return [] unless scholar

    names = [ scholar.full_name, scholar.name ].compact_blank.map(&:squish)
    words = names.first.to_s.split
    names << "#{words.first} #{words.last}" if words.size > 2
    names.uniq.sort_by { -_1.length }
  end

  # A part made of two or more whole words of the series title, like the
  # first half of a series that covers two books.
  def repeats_series_title?(part, series)
    words = normalize(part)
    return false unless words.include?(" ")

    " #{normalize(series.title)} ".include?(" #{words} ")
  end

  def series_titles(series)
    title = series.title.to_s.squish
    [ title, title.sub(/\A(?:\(مستمر\)\s*)?(?:سلسلة\s+)?/, "") ].compact_blank.uniq
  end

  def loose(text)
    pattern = text.squish.each_char.map do |char|
      next "\\s+" if char == " "

      "#{LETTER_VARIANTS[char] || Regexp.escape(char)}#{TASHKEEL}"
    end
    Regexp.new("(?<!\\p{L})#{pattern.join}(?!\\p{L})")
  end

  def normalize(text)
    TypesenseSearch::ArabicText.normalize(text.to_s).squish
  end
end
