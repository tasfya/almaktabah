module Lessons
  # Read-only report of lessons whose title or position cannot be trusted:
  # placeholder titles, positions copied from the id or left at a sentinel,
  # duplicate positions within a series, and series whose numbered titles
  # (a leading "12." or "الدرس 12") disagree with the position order.
  class OrderAudit
    SENTINEL_POSITION = 9999
    TITLE_NUMBER = /\A\s*([0-9٠-٩]+)\s*[.\-–)]|(?:الدرس|الحلقة|المجلس|الشريط|اللقاء|الجزء)\s*(?:رقم\s*)?\(?([0-9٠-٩]+)|\(([0-9٠-٩]+)\)\s*\z/

    Finding = Struct.new(:kind, :series, :detail, keyword_init: true)

    def self.title_number(title)
      match = TITLE_NUMBER.match(title.to_s) or return nil
      match.captures.compact.first.tr("٠-٩", "0-9").to_i
    end

    def initialize(out: $stdout)
      @out = out
    end

    def findings
      @findings ||= Series.includes(:scholar).find_each.flat_map { series_findings(_1) } + series_title_findings
    end

    def call
      findings.group_by(&:kind).each do |kind, list|
        @out.puts "## #{kind} (#{list.size})"
        list.each { @out.puts "- series #{_1.series.id} «#{_1.series.title}» (#{_1.series.scholar&.name}, domains #{domain_ids(_1.series)}, #{_1.series.published? ? "published" : "unpublished"}): #{_1.detail}" }
      end
      findings
    end

    private

    def series_findings(series)
      lessons = series.lessons.reorder(:position, :id).pluck(:id, :position, :title, :description)
      return [] if lessons.empty?

      found = []
      placeholders = lessons.select { Lesson.placeholder_title?(_3) }
      found << finding(:placeholder_lesson_titles, series, placeholders.map { "##{_1} «#{_3}»" }.join(", ")) if placeholders.any?

      descriptions = lessons.select { _4.present? && Lesson.placeholder_title?(_4) }
      found << finding(:placeholder_lesson_descriptions, series, descriptions.map { "##{_1} «#{_4}»" }.join(", ")) if descriptions.any?

      copied = lessons.count { |id, position, _| position == id && position > lessons.size }
      found << finding(:position_copied_from_id, series, "#{copied}/#{lessons.size} lessons") if copied.positive?

      sentinels = lessons.select { |_, position, _| position.nil? || position >= SENTINEL_POSITION }
      found << finding(:sentinel_or_missing_position, series, sentinels.map { "##{_1}=#{_2.inspect}" }.join(", ")) if sentinels.any?

      duplicated = lessons.group_by { _2 }.count { |_, group| group.size > 1 }
      found << finding(:duplicate_positions, series, "#{duplicated} repeated positions over #{lessons.size} lessons") if duplicated.positive?

      numbers = lessons.map { self.class.title_number(_3) }
      if numbers.compact.size >= 2 && numbers.compact.each_cons(2).any? { |a, b| b < a }
        clear = numbers.none?(&:nil?) && numbers.uniq.size == numbers.size
        inversions = numbers.compact.each_cons(2).count { |a, b| b < a }
        found << finding(clear ? :title_numbers_contradict_positions : :title_numbers_partly_out_of_order, series,
                         "#{inversions} descents, #{numbers.compact.size}/#{lessons.size} titles numbered")
      end
      found
    end

    def series_title_findings
      Series.includes(:scholar).select { Lesson.placeholder_title?(_1.title) }.map { finding(:placeholder_series_titles, _1, "«#{_1.title}»") }
    end

    def finding(kind, series, detail)
      Finding.new(kind: kind, series: series, detail: detail)
    end

    def domain_ids(series)
      series.domain_assignments.map(&:domain_id).sort.join(",").presence || "none"
    end
  end
end
