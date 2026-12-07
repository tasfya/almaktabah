namespace :series do
  desc "Remove published series with no published lesson from search. Dry run unless DRY_RUN=0."
  task unlist_empty: :environment do
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    empty = Series.published.where.not(id: Lesson.published.select(:series_id))
    puts "#{empty.count} published series have no published lesson"
    empty.includes(:scholar).find_each { |series| puts "  #{series.id} #{series.scholar&.name} — #{series.title}" }
    if dry_run
      puts "Dry run: search unchanged. DRY_RUN=0 removes them."
    else
      empty.find_each(&:typesense_index!)
      puts "Removed from search."
    end
  end
end
