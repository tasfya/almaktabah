namespace :programs do
  desc "Link each imported lesson item to its text's matn item from the import manifest. " \
       "Only fills lessons that have no matn yet. Dry run (rolled back) unless DRY_RUN=0."
  task :link_matn, [ :manifest_path ] => :environment do |_, args|
    path = args[:manifest_path].presence || "data/imports/mtoon_altawheed/manifest.json"
    TelegramImport::MatnLinker.new(manifest: JSON.parse(File.read(path)), dry_run: ENV.fetch("DRY_RUN", "1") != "0").call
  rescue TelegramImport::PreflightError, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end
end
