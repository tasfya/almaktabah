namespace :media_monitor do
  desc "CSV of published records whose media fails, as the media monitor last found them"
  task report: :environment do
    puts MediaMonitor::Report.new.to_csv
  end
end
