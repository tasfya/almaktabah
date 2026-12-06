module Programs
  # The cohort overview folded by matn. A group starts at a matn book that a
  # lesson points at (through matn_item_id, never by position) or at the
  # first lesson of another matn; exams and other books stay in the group they
  # fall in. Lessons whose matn is missing or hidden get a group with no matn.
  class OverviewGroups
    def initialize(progress)
      @progress = progress
    end

    def groups
      @groups ||= build.map { |group| summarize(group) }
    end

    # A group's items by cohort week, with the same counts and states as a
    # group. The week holding today counts as current even before its first
    # lesson is released.
    def weeks(group)
      group[:items].chunk_while { week_number(_1) == week_number(_2) }.map do |items|
        week = summarize({ number: week_number(items.first), items: items })
        week[:state] = :current if week[:state] == :future && week[:number] == week_of(@progress.today)
        week
      end
    end

    def week_number(item)
      week_of(@progress.slot_for(item).available_on)
    end

    private

    def week_of(date)
      (date - @progress.enrollment.cohort.starts_on).to_i / 7 + 1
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
      return matn_of(item) if item.lesson?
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

      pending_exam = items.any? { _1.exam? && %i[open not_ready].include?(@progress.exam_state(_1)) }
      all_ticked && !pending_exam && items.all? { @progress.available?(_1) } ? :done : :current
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
