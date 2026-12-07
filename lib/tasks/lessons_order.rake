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
end
