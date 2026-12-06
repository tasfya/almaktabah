namespace :programs do
  desc "Link each imported lesson item to its text's matn item from the import manifest. " \
       "Only fills lessons that have no matn yet. Dry run (rolled back) unless DRY_RUN=0."
  task :link_matn, [ :manifest_path ] => :environment do |_, args|
    path = args[:manifest_path].presence || "data/imports/mtoon_altawheed/manifest.json"
    TelegramImport::MatnLinker.new(manifest: JSON.parse(File.read(path)), dry_run: ENV.fetch("DRY_RUN", "1") != "0").call
  rescue TelegramImport::PreflightError, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end

  desc "Set lesson items' matn_page from a reviewed CSV (text_key,n,page,verified) next to the import manifest. " \
       "Only fills lessons that have no page unless FORCE=1. Dry run (rolled back) unless DRY_RUN=0."
  task :apply_matn_pages, [ :csv_path ] => :environment do |_, args|
    path = args[:csv_path].presence || "data/imports/mtoon_altawheed/matn_pages.csv"
    Programs::MatnPageApplier.new(path, force: ENV["FORCE"] == "1", dry_run: ENV.fetch("DRY_RUN", "1") != "0").call
  rescue Programs::MatnPageApplier::Invalid, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end
end
