module Programs
  # The cohort overview folded by matn. A group starts at a matn book that a
  # lesson points at (through matn_item_id, never by position) or at the
  # first lesson of another matn; other items (exams, other books, lessons
  # whose matn is missing or hidden) stay in the group they fall in.
  class OverviewGroups
    def initialize(progress)
      @progress = progress
    end

    # Each group's :id is unique even when one matn's lessons come in two runs.
    def groups
      @groups ||= build.map { |group| summarize(group.merge(id: "matn_group_#{group[:items].first.id}")) }
    end

    # A group's items by cohort week, with the same counts and states as a
    # group. An exam stays in the week of the item before it, since its window
    # may open after the next lesson. The week holding today counts as current
    # even before its first lesson is released.
    def weeks(group)
      numbers = week_numbers(group[:items])
      group[:items].each_with_index.chunk_while { |(_, a), (_, b)| numbers[a] == numbers[b] }.each_with_index.map do |run, index|
        number = numbers[run.first.last]
        week = summarize({ id: "#{group[:id]}_week_#{index + 1}", number: number, items: run.map(&:first) })
        week[:state] = :current if week[:state] == :future && number == week_of(@progress.today)
        week
      end
    end

    private

    def week_numbers(items)
      items.each_with_index.map { |item, index| item.exam? && index.positive? ? nil : week_of(@progress.slot_for(item).available_on) }
           .each_with_object([]) { |number, numbers| numbers << (number || numbers.last) }
    end

    # Week 1 is the first cohort week that holds a lesson.
    def week_of(date)
      [ (@progress.week_start_on(date) - first_week_start).to_i / 7 + 1, 1 ].max
    end

    def first_week_start
      @first_week_start ||= @progress.week_start_on(
        @progress.lesson_items.map { |lesson| @progress.slot_for(lesson).available_on }.min || @progress.enrollment.cohort.starts_on
      )
    end

    def build
      groups = []
      @progress.items.each do |item|
        key = group_key(item, groups.last)
        if groups.empty? || groups.last[:matn] != key
          groups << { matn: key, items: [ item ] }
        else
          groups.last[:items] << item
        end
      end
      groups
    end

    def group_key(item, current)
      return matn_of(item) || current&.dig(:matn) if item.lesson?
      return item if matn_ids.include?(item.id)

      current&.dig(:matn)
    end

    def summarize(group)
      lessons = group[:items].select(&:lesson?)
      done = lessons.count { @progress.ticked?(_1) }
      group.merge(done: done, total: lessons.size, state: state(group[:items], done == lessons.size))
    end

    def state(items, all_ticked)
      return :future if items.none? { @progress.available?(_1) }

      all_ticked && items.none? { coming_exam?(_1) } && items.all? { @progress.available?(_1) } ? :done : :current
    end

    def coming_exam?(item)
      item.exam? && (%i[open not_ready].include?(@progress.exam_state(item)) || @progress.upcoming_exams.include?(item))
    end

    def matn_of(lesson)
      visible_books_by_id[lesson.matn_item_id] if lesson.matn_item_id
    end

    def matn_ids
      @matn_ids ||= @progress.lesson_items.filter_map { matn_of(_1)&.id }.to_set
    end

    def visible_books_by_id
      @visible_books_by_id ||= @progress.items.select(&:book?).index_by(&:id)
    end
  end
end
