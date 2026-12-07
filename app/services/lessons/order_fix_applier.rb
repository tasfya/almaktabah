require "csv"

module Lessons
  # Applies a reviewed CSV (series_id,lesson_id,current_position,current_title,
  # new_position,new_title) of lesson positions and titles. Every row must still
  # match the lesson as it is now, or nothing is written. Ids, and so URLs, never
  # change. Writes skip callbacks: a renumbering must not queue audio jobs.
  class OrderFixApplier
    class Invalid < StandardError; end

    def initialize(csv_path, dry_run: true, out: $stdout)
      @csv_path = csv_path
      @dry_run = dry_run
      @out = out
    end

    def call
      plans = CSV.read(@csv_path, headers: true).map { plan(_1) }
      ActiveRecord::Base.transaction do
        # Positions are unique per series, so moves that swap places go
        # through a temporary negative position first.
        Lesson.unscoped.where(id: plans.map { _1[:lesson].id }).update_all("position = -id")
        plans.each { apply(_1) }
        raise ActiveRecord::Rollback if @dry_run
      end
      @out.puts "#{plans.size} lessons in #{plans.map { _1[:lesson].series_id }.uniq.size} series#{' (dry run: nothing written)' if @dry_run}"
      plans.size
    end

    private

    def plan(row)
      lesson = Lesson.unscoped.find_by(id: row["lesson_id"]) or raise Invalid, "lesson #{row['lesson_id']} not found"
      expected = { series_id: row["series_id"].to_i, position: row["current_position"].to_i, title: row["current_title"] }
      actual = { series_id: lesson.series_id, position: lesson.position, title: lesson.title }
      raise Invalid, "lesson #{lesson.id} changed since the CSV was written: #{actual} != #{expected}" if actual != expected

      { lesson: lesson, position: new_position(row), title: row["new_title"].presence || lesson.title, before: actual }
    end

    def new_position(row)
      Integer(row["new_position"], 10)
    rescue ArgumentError, TypeError
      raise Invalid, "lesson #{row['lesson_id']}: new_position #{row['new_position'].inspect} is not a number"
    end

    def apply(plan)
      lesson = plan[:lesson]
      lesson.assign_attributes(position: plan[:position], title: plan[:title])
      lesson.validate!
      lesson.update_columns(position: lesson.position, title: lesson.title, updated_at: Time.current)
      title_change = " «#{plan[:before][:title]}» → «#{lesson.title}»" if plan[:before][:title] != lesson.title
      @out.puts "series #{lesson.series_id} lesson #{lesson.id}: position #{plan[:before][:position]} → #{lesson.position}#{title_change}"
    end
  end
end
