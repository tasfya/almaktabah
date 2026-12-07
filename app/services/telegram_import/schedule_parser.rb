module TelegramImport
  # Parses the program schedule PDF after `pdftotext -layout` into ordered rows:
  #
  #   { "kind" => "lesson", "text_key" => "qawaid", "n" => 1, "date" => Date }
  #   { "kind" => "exam", "title" => String, "text_keys" => [..], "range" => [from, to] | nil,
  #     "opens_on" => Date, "closes_on" => Date }
  #   { "kind" => "break", "title" => String }
  #
  # The PDF writes dates as M/D without a year and in visual (right-to-left)
  # order, so a window "11/21-11/19" means 19 → 21 November. Years start at
  # `start_year` and advance whenever the month goes down; a date written in
  # full, "2025/1/1", sets the year.
  class ScheduleParser
    class Error < StandardError; end

    DATE = %r{(?:\d{4}\s*/\s*)?\d+\s*/\s*\d+}
    ROW = %r{\A(?<title>.*?)\s{2,}(?<dates>#{DATE}(?:\s*[-–]\s*#{DATE})?)\s{2,}}
    BREAK = /إجازة/

    # texts: [{ "key" =>, "schedule" => }]
    def initialize(text, texts:, start_year:)
      @lines = text.to_s.lines.map { |line| TextCleaner.latin_digits(line.gsub(TextCleaner::INVISIBLE, "")).strip }
      @matchers = texts.map { |t| [ t.fetch("key"), ArabicFold.call(t.fetch("schedule")) ] }
      @year = start_year
      @month = nil
    end

    def rows
      @rows ||= begin
        rows = []
        wrapping = false
        @lines.each do |line|
          row = parse(line)
          if row.nil? && wrapping && line.present?
            continue_exam(rows.last, line)
          else
            rows << row if row.is_a?(Hash)
            wrapping = row.is_a?(Hash) && row["kind"] == "exam"
          end
        end
        rows
      end
    end

    private

    def parse(line)
      return { "kind" => "break", "title" => TextCleaner.clean(line) } if line.match?(BREAK)

      match = ROW.match(line) or return
      title = TextCleaner.clean(match[:title])
      return :placeholder if title.match?(/\A([-–]|\*+)\z/)

      dates = match[:dates].delete(" ").split(/[-–]/).map { |d| d.split("/").map(&:to_i) }
      exam?(title) ? exam_row(title, dates) : lesson_row(title, dates.first)
    end

    # «اختبار …» or «الاختبار الأول …», which the PDF extracts as «االختبار».
    def exam?(title)
      ArabicFold.call(title).start_with?(ArabicFold.call("اختبار"))
    end

    def lesson_row(title, date_parts)
      keys = text_keys(title)
      raise Error, "schedule row matches #{keys.size} texts: #{title}" unless keys.one?

      n = TextCleaner.numbers(title).last || 1
      { "kind" => "lesson", "text_key" => keys.first, "n" => n, "date" => date(*date_parts) }
    end

    def exam_row(title, pairs)
      keys = text_keys(title)
      raise Error, "exam row matches no text: #{title}" if keys.empty?

      first, last = pairs.reverse.map { date(*_1) }
      { "kind" => "exam", "title" => title, "text_keys" => keys, "range" => range(title),
        "opens_on" => first, "closes_on" => last || first }
    end

    # An exam title the PDF wraps onto the next lines, which carry no dates.
    def continue_exam(row, line)
      row["title"] = "#{row['title']} #{TextCleaner.clean(line)}"
      row["text_keys"] = text_keys(row["title"])
      row["range"] = range(row["title"])
    end

    def range(title)
      numbers = TextCleaner.numbers(title)
      numbers.minmax if numbers.size == 2
    end

    def text_keys(title)
      folded = ArabicFold.call(title)
      @matchers.select { |_, needle| folded.include?(needle) }.map(&:first)
    end

    def date(*parts)
      year, month, day = parts.size == 3 ? parts : [ nil, *parts ]
      if year
        raise Error, "date #{parts.join('/')} is not in #{@year} or #{@year + 1}" unless year.in?(@year..@year + 1)

        @year = year
      elsif @month && month < @month then @year += 1
      end
      @month = month
      Date.new(@year, month, day)
    end
  end
end
