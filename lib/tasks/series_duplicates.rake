namespace :series do
  desc "Report likely duplicate and vaguely named series per site, for a person to merge or rename (read-only)"
  task duplicate_report: :environment do
    SeriesDuplicateReport.new.call
  end
end
