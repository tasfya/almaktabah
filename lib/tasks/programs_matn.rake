namespace :programs do
  desc "Link each imported lesson item to its text's matn item from the import manifest. " \
       "Only fills lessons that have no matn yet. Dry run (rolled back) unless DRY_RUN=0."
  task :link_matn, [ :manifest_path ] => :environment do |_, args|
    path = args[:manifest_path].presence || "data/imports/mtoon_altawheed/manifest.json"
    TelegramImport::MatnLinker.new(manifest: JSON.parse(File.read(path)), dry_run: ENV.fetch("DRY_RUN", "1") != "0").call
  rescue TelegramImport::PreflightError, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end

  desc "Name each imported matn item by its text's short title from the import manifest. " \
       "Only fills a blank title_override. Dry run (rolled back) unless DRY_RUN=0."
  task :name_matn, [ :manifest_path ] => :environment do |_, args|
    path = args[:manifest_path].presence || "data/imports/mtoon_altawheed/manifest.json"
    TelegramImport::MatnNamer.new(manifest: JSON.parse(File.read(path)), dry_run: ENV.fetch("DRY_RUN", "1") != "0").call
  rescue TelegramImport::PreflightError, ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end

  desc "Render the page images of every matn (visible book item) of a program. Skips pages already rendered. " \
       "Dry run unless DRY_RUN=0: lists each matn with its PDF page count and rendered pages, and writes nothing"
  task :render_matn_pages, [ :program_id ] => :environment do |_, args|
    program = Program.find_by(id: args[:program_id]) || abort("usage: bin/rails 'programs:render_matn_pages[program_id]'")
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"

    books = Book.where(id: program.program_items.book.where(hidden: false).select(:book_id)).select(&:matn_of_visible_item?)
    books.each do |book|
      if dry_run
        pdf_pages = book.file.attached? ? book.file.open { |pdf| Books::RenderPagesJob.pdf_page_count(pdf.path) } : "no file"
        puts "#{book.id}\t#{book.title}\tpdf pages: #{pdf_pages}\trendered: #{book.page_count}"
      else
        Books::RenderPagesJob.perform_now(book)
        puts "#{book.id}\t#{book.title}\trendered: #{book.page_count}"
      end
    end
    puts "#{books.size} books, #{books.sum(&:page_count)} pages rendered#{" (dry run, nothing written)" if dry_run}"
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
