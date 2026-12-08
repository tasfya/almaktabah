require "csv"

module Lessons
  # Moves lessons that a January 2026 import filed under the wrong scholar's
  # series into a series of their own scholar, from a reviewed CSV
  # (data/fixes/843_reattribution.csv). Each row must still match the lesson as
  # it is now, or nothing is written. Lesson ids, positions and audio stay; the
  # old URLs 301 to the new ones (LessonsController#moved_lesson).
  #
  # Target series are found or created by (scholar, title) and published.
  # Rows marked merge join an existing series of that scholar (which keeps its
  # sites); rows marked move must not land in a series holding other lessons.
  # Series and lessons follow the scholar-site rule (ScholarSite): they go on
  # 3ilm.org and on the target scholar's own site if he has one, and leave any
  # other scholar's site. Rows marked needs_decision are listed and skipped.
  # Every published lesson must end up served on exactly those sites, or the
  # whole run is refused.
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
      moves, skipped = rows.partition { %w[move merge].include?(_1["decision"]) }
      report_skipped(skipped)

      touched = []
      ActiveRecord::Base.transaction do
        lessons = Lesson.unscoped.includes(:series).where(id: moves.map { _1["lesson_id"] }).index_by(&:id)
        served = lessons.values.select { _1.published? && _1.series.published? }.map(&:id)
        moves.group_by { [ _1["target_scholar_id"].to_i, _1["target_series_title"] ] }.each do |(scholar_id, title), group|
          touched.concat(move_group(scholar_id, title, group, lessons))
        end
        check_served(served, moves)
        report_sites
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
      merge = group.map { _1["decision"] }.uniq == [ "merge" ]
      raise Invalid, "«#{title}»: a group must be all move or all merge" if !merge && group.any? { _1["decision"] == "merge" }
      raise Invalid, "«#{title}»: no series of scholar #{scholar_id} to merge into" if merge && !target
      if merge
        similar = group.flat_map { _1["similar_series_ids"].to_s.split(/[ ;|,]+/).map(&:to_i) }
        raise Invalid, "«#{title}»: series #{target.id} is not the reviewed one (#{similar.join(', ')})" if similar.any? && !similar.include?(target.id)
        raise Invalid, "«#{title}»: source series #{sources.reject(&:published?).map(&:id).join(', ')} is unpublished" unless sources.all?(&:published?)
      end
      refuse_foreign_lessons(target, group) if target && !merge
      raise Invalid, "series #{target.id} «#{target.title}» is unpublished" if target && !target.published?
      raise Invalid, "«#{title}»: source series #{sources.map(&:id).join(', ')} differ in published" if sources.map(&:published?).uniq.size > 1
      @out.puts "#{target ? "series #{target.id} (existing)" : 'new series'} «#{title}» under #{Scholar.find(scholar_id).name}: " \
        "#{pending.size} lessons from series #{sources.map(&:id).join(', ')}"
      unless target
        target = create_series(scholar_id, title, sources.first)
        place(target, scholar_id)
      end
      pending.each do |row|
        lesson = lessons.fetch(row["lesson_id"].to_i)
        position = target_position(row)
        if Lesson.unscoped.where(series_id: target.id, position: position).where.not(id: lesson.id).exists?
          raise Invalid, "lesson #{lesson.id}: position #{position} is taken in series #{target.id}"
        end
        lesson.update_columns(series_id: target.id, position: position, updated_at: Time.current)
        place(lesson, scholar_id)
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

    # create! assigns the scholar's default sites itself; count them so the
    # report lists every site the series lands on.
    def create_series(scholar_id, title, source)
      series = Series.create!(scholar_id: scholar_id, title: title, category: source.category,
        published: source.published, published_at: source.published_at)
      series.domain_ids.each { count_site_change(series, :on, _1) }
      series
    end

    # On the hub and the scholar's own site; off every other scholar's site.
    # Sites that belong to no scholar are left as they are.
    def place(record, scholar_id)
      wanted = target_site_ids(scholar_id)
      removed = record.domain_assignments.where(domain_id: scholar_site_ids - wanted)
      removed.pluck(:domain_id).each { count_site_change(record, :off, _1) }
      removed.delete_all
      (wanted - record.domain_assignments.pluck(:domain_id)).each do |domain_id|
        count_site_change(record, :on, domain_id)
        record.domain_assignments.create!(domain_id: domain_id)
      end
    end

    def count_site_change(record, way, domain_id)
      @site_changes ||= Hash.new(0)
      @site_changes[[ record.class.name, way, domain_id ]] += 1
    end

    def target_site_ids(scholar_id)
      @target_site_ids ||= {}
      @target_site_ids[scholar_id] ||= begin
        scholar = Scholar.find(scholar_id)
        own = [ scholar.site_domain_id, scholar.default_domain_id ].compact & scholar_site_ids
        [ hub.id, *own ].uniq.sort
      end
    end

    def scholar_site_ids
      @scholar_site_ids ||= ScholarSite.all.map { _1.domain.id }
    end

    def hub
      @hub ||= Domain.find_by!(name: Domain::ILM_NAME)
    end

    def report_sites
      hosts = Domain.pluck(:id, :host).to_h
      @site_changes.to_h.sort_by { |(type, way, id), _| [ type, id, way ] }.each do |(type, way, domain_id), count|
        @out.puts "sites: #{count} #{type == 'Lesson' ? 'lessons' : 'series'} #{way == :on ? 'added to' : 'removed from'} #{hosts[domain_id]}"
      end
    end

    def report_emptied(series)
      series.select { _1.persisted? && !Lesson.unscoped.exists?(series_id: _1.id) }.each do |emptied|
        @out.puts "series #{emptied.id} «#{emptied.title}» has no lessons left (still #{emptied.published? ? 'published' : 'unpublished'})"
      end
    end

    # Lesson#served_on? for every site at once: the lesson and its published
    # series must both be assigned to the site.
    def served_sites(ids)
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

    # Lessons served before the move must be served on exactly their target
    # scholar's sites after it.
    def check_served(ids, moves)
      targets = moves.to_h { [ _1["lesson_id"].to_i, target_site_ids(_1["target_scholar_id"].to_i) ] }
      after = served_sites(ids)
      wrong = ids.filter_map do |id|
        "lesson #{id}: served on #{after[id].sort}, expected #{targets[id]}" if after[id].sort != targets[id]
      end
      raise Invalid, "lessons not served on their scholar's sites:\n#{wrong.first(20).join("\n")}" if wrong.any?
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
