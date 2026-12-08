namespace :lessons do
  desc "Report placeholder lesson titles and series whose lesson order looks wrong (read-only)"
  task order_audit: :environment do
    Lessons::OrderAudit.new.call
  end

  desc "Clear lesson descriptions that are placeholders (digits or one repeated character). Dry run unless DRY_RUN=0."
  task clear_placeholder_descriptions: :environment do
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    lessons = Lesson.unscoped.where.not(description: [ nil, "" ]).select { Lesson.placeholder_title?(_1.description) }
    lessons.each do |lesson|
      puts "series #{lesson.series_id} lesson #{lesson.id}: description «#{lesson.description}» cleared"
      lesson.update_columns(description: nil, updated_at: Time.current) unless dry_run
    end
    puts "#{lessons.size} lessons#{' (dry run: nothing written)' if dry_run}"
  end

  desc "Set lesson positions and titles from a reviewed CSV (series_id,lesson_id,current_position,current_title," \
       "new_position,new_title). Dry run (rolled back) unless DRY_RUN=0."
  task :apply_order, [ :csv_path ] => :environment do |_, args|
    path = args[:csv_path].presence || abort("usage: bin/rails 'lessons:apply_order[data/fixes/<file>.csv]'")
    Lessons::OrderFixApplier.new(path, dry_run: ENV.fetch("DRY_RUN", "1") != "0").call
  rescue Lessons::OrderFixApplier::Invalid, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end

  desc "Unpublish lessons IDS=1,2,3 (their pages then redirect or 404, and search drops them). Dry run (rolled back) unless DRY_RUN=0."
  task unpublish: :environment do
    ids = ENV["IDS"].to_s.split(",").presence || abort("usage: IDS=1,2,3 bin/rails lessons:unpublish")
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    lessons = Lesson.unscoped.where(id: ids).order(:id).to_a
    abort "lessons not found: #{(ids.map(&:to_i) - lessons.map(&:id)).join(',')}" if lessons.size != ids.size
    ActiveRecord::Base.transaction do
      lessons.each do |lesson|
        was = lesson.published?
        lesson.update!(published: false)
        puts "series #{lesson.series_id} lesson #{lesson.id} «#{lesson.title}»: published #{was} → #{lesson.published?}"
      end
      raise ActiveRecord::Rollback if dry_run
    end
    puts "#{lessons.size} lessons#{' (dry run: nothing written)' if dry_run}"
  end

  desc "Move lessons filed under the wrong scholar into their scholar's series, from a reviewed CSV " \
       "(data/fixes/843_reattribution.csv). SERIES=1,2 limits it to those source series. Dry run (rolled back) unless DRY_RUN=0."
  task :reattribute, [ :csv_path ] => :environment do |_, args|
    path = args[:csv_path].presence || abort("usage: bin/rails 'lessons:reattribute[data/fixes/843_reattribution.csv]'")
    series_ids = ENV["SERIES"].presence&.split(",")
    Lessons::Reattribution.new(path, dry_run: ENV.fetch("DRY_RUN", "1") != "0", series_ids: series_ids).call
  rescue Lessons::Reattribution::Invalid, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end

  desc "Unpublish lessons that copy another lesson's recording, from a CSV (lesson_id,current_series_id,duplicate_of_id,how); their URLs 301 to the original. Dry run unless DRY_RUN=0"
  task :mark_duplicates, [ :csv_path ] => :environment do |_, args|
    path = args[:csv_path].presence || abort("usage: bin/rails 'lessons:mark_duplicates[data/fixes/843_duplicates.csv]'")
    Lessons::DuplicateMarking.new(path, dry_run: ENV.fetch("DRY_RUN", "1") != "0").call
  rescue Lessons::DuplicateMarking::Invalid, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end
end
