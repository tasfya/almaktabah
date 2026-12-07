require "csv"

module Lessons
  # Moves lessons that a January 2026 import filed under the wrong scholar's
  # series into a series of their own scholar, from a reviewed CSV
  # (data/fixes/843_reattribution.csv). Each row must still match the lesson as
  # it is now, or nothing is written. Lesson ids, positions and audio stay; the
  # old URLs 301 to the new ones (LessonsController#moved_lesson).
  #
  # Target series are found or created by (scholar, title), published and on
  # the same sites as the series the lesson leaves. Rows marked needs_decision
  # are listed and skipped. Every lesson must be served on the same sites after
  # the move as before, or the whole run is refused.
  class Reattribution
    class Invalid < StandardError; end

    def initialize(csv_path, dry_run: true, series_ids: nil, out: $stdout)
      @csv_path = csv_path
      @dry_run = dry_run
      @series_ids = series_ids&.map(&:to_i)
      @out = out
    end

    def call
      rows = CSV.read(@csv_path, headers: true)
      rows = rows.select { @series_ids.include?(_1["current_series_id"].to_i) } if @series_ids
      moves, skipped = rows.partition { _1["decision"] == "move" }
      report_skipped(skipped)

      touched = []
      ActiveRecord::Base.transaction do
        lessons = Lesson.unscoped.includes(:series).where(id: moves.map { _1["lesson_id"] }).index_by(&:id)
        served_before = served_sites(lessons.values)
        moves.group_by { [ _1["target_scholar_id"].to_i, _1["target_series_title"] ] }.each do |(scholar_id, title), group|
          touched.concat(move_group(scholar_id, title, group, lessons))
        end
        check_served(lessons.values, served_before)
        report_emptied(touched.uniq)
        raise ActiveRecord::Rollback if @dry_run
      end
      reindex(touched.uniq) unless @dry_run
      @out.puts "#{moves.size} lessons moved into #{moves.map { [ _1['target_scholar_id'], _1['target_series_title'] ] }.uniq.size} series, " \
        "#{skipped.size} left for a decision#{' (dry run: nothing written)' if @dry_run}"
      moves.size
    end

    private

    def move_group(scholar_id, title, group, lessons)
      target = Series.find_by(scholar_id: scholar_id, title: title)
      pending = group.reject { applied?(_1, lessons, target) }
      @out.puts "already moved: #{group.size - pending.size} lessons into series #{target.id}" if pending.size < group.size
      return [] if pending.empty?

      sources = pending.map { lesson_for(_1, lessons).series }.uniq
      refuse_foreign_lessons(target, group) if target
      @out.puts "#{target ? "series #{target.id} (existing)" : 'new series'} «#{title}» under #{Scholar.find(scholar_id).name}: " \
        "#{pending.size} lessons from series #{sources.map(&:id).join(', ')}"
      target ||= create_series(scholar_id, title, sources.first)
      pending.each do |row|
        lesson = lessons.fetch(row["lesson_id"].to_i)
        position = target_position(row)
        if Lesson.unscoped.where(series_id: target.id, position: position).where.not(id: lesson.id).exists?
          raise Invalid, "lesson #{lesson.id}: position #{position} is taken in series #{target.id}"
        end
        lesson.update_columns(series_id: target.id, position: position, updated_at: Time.current)
        @out.puts "  lesson #{lesson.id}: series #{row['current_series_id']} position #{row['current_position']} → series #{target.id} position #{position}"
      end
      [ *sources, target ]
    end

    # A row a previous run (e.g. the pilot) already applied.
    def applied?(row, lessons, target)
      lesson = lessons[row["lesson_id"].to_i]
      target && lesson && lesson.series_id == target.id && lesson.position == target_position(row)
    end

    def target_position(row)
      Integer(row["target_position"], 10)
    rescue ArgumentError, TypeError
      raise Invalid, "lesson #{row['lesson_id']}: target_position #{row['target_position'].inspect} is not a number"
    end

    # The CSV was built when no target series existed; one holding other
    # lessons means the data changed, and merging into it needs a decision.
    def refuse_foreign_lessons(target, group)
      foreign = Lesson.unscoped.where(series_id: target.id).where.not(id: group.map { _1["lesson_id"].to_i }).count
      raise Invalid, "series #{target.id} «#{target.title}» already holds #{foreign} other lessons" if foreign.positive?
    end

    def lesson_for(row, lessons)
      lesson = lessons[row["lesson_id"].to_i] or raise Invalid, "lesson #{row['lesson_id']} not found"
      expected = [ row["current_series_id"].to_i, row["current_position"].to_i ]
      actual = [ lesson.series_id, lesson.position ]
      raise Invalid, "lesson #{lesson.id} changed since the CSV was written: #{actual} != #{expected}" if actual != expected

      lesson
    end

    # Series.create! also assigns the scholar's own sites; the moved lessons
    # are not on those, so the series keeps exactly the source's sites.
    def create_series(scholar_id, title, source)
      series = Series.create!(scholar_id: scholar_id, title: title, category: source.category,
        published: source.published, published_at: source.published_at)
      series.domain_assignments.where.not(domain_id: source.domain_ids).delete_all
      source.domains.each { series.assign_to(_1) unless series.assigned_to?(_1) }
      series
    end

    def report_emptied(series)
      series.select { _1.persisted? && !Lesson.unscoped.exists?(series_id: _1.id) }.each do |emptied|
        @out.puts "series #{emptied.id} «#{emptied.title}» has no lessons left (still #{emptied.published? ? 'published' : 'unpublished'})"
      end
    end

    # Lesson#served_on? for every site at once: the lesson and its published
    # series must both be assigned to the site.
    def served_sites(lessons)
      ids = lessons.map(&:id)
      series_ids = Lesson.unscoped.where(id: ids).pluck(:id, :series_id).to_h
      published = Series.published.where(id: series_ids.values.uniq).pluck(:id).to_set
      series_sites = assignments("Series", series_ids.values.uniq)
      lesson_sites = assignments("Lesson", ids)
      ids.to_h do |id|
        sites = published.include?(series_ids[id]) ? lesson_sites[id] & series_sites[series_ids[id]] : []
        [ id, sites ]
      end
    end

    def assignments(type, ids)
      DomainAssignment.where(assignable_type: type, assignable_id: ids).pluck(:assignable_id, :domain_id)
        .group_by(&:first).transform_values { _1.map(&:last) }.tap { _1.default = [] }
    end

    def check_served(lessons, before)
      after = served_sites(lessons)
      lost = before.filter_map { |id, sites| "lesson #{id}: #{sites - after[id]}" if (sites - after[id]).any? }
      raise Invalid, "lessons no longer served on a site:\n#{lost.first(20).join("\n")}" if lost.any?
    end

    def report_skipped(rows)
      rows.group_by { [ _1["current_series_id"], _1["target_scholar"], _1["target_series_title"], _1["reason"], _1["similar_series_ids"] ] }
        .each do |(series_id, scholar, title, reason, similar), group|
          @out.puts "needs a decision (#{reason}): #{group.size} lessons of series #{series_id} by #{scholar} «#{title}»" \
            "#{" — similar series #{similar}" if similar.present?}"
        end
    end

    def reindex(series)
      series.each { Typesense::TypesenseJob.perform_later(_1, "typesense_index!") }
    end
  end
end
