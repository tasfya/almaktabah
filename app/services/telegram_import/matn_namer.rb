module TelegramImport
  # Names each matn item of an imported program by its text's short title
  # («كتاب الكبائر» rather than the book's full title), as the manifest lists
  # it. Only fills a blank title_override, so a re-run and an admin's own title
  # are left alone. A dry run rolls back.
  class MatnNamer
    def initialize(manifest:, dry_run: true, io: $stdout)
      @manifest = manifest
      @source = manifest.fetch("source")
      @dry_run = dry_run
      @io = io
    end

    def call
      program = lookup("program") or raise PreflightError, "no imported program for #{@source}"
      @io.puts(@dry_run ? "DRY RUN — rolled back" : "NAME MATN")
      named = 0
      ActiveRecord::Base.transaction do
        @manifest["texts"].select { _1["matn"] }.each do |text|
          item = lookup("item:message:#{text.dig('matn', 'message_id')}")
          next @io.puts("#{text['key']}: not found") if item.nil? || item.program_id != program.id
          next @io.puts("#{text['key']}: kept «#{item.title_override}»") if item.title_override.present?

          item.update!(title_override: text["title"])
          named += 1
          @io.puts("#{text['key']}: «#{text['title']}»")
        end
        @io.puts("named #{named} matn items")
        raise ActiveRecord::Rollback if @dry_run
      end
      named
    end

    private

    def lookup(external_id) = TelegramImportRecord.lookup(@source, external_id)
  end
end
