module TelegramImport
  # Links each lesson item of an imported program to its text's matn item, as
  # the manifest lists them (never by position: hidden transcripts sit between
  # the lessons). Only sets matn_item_id on lesson items that have none, so a
  # re-run and an admin's own link are left alone. A dry run rolls back.
  class MatnLinker
    def initialize(manifest:, dry_run: true, io: $stdout)
      @manifest = manifest
      @source = manifest.fetch("source")
      @dry_run = dry_run
      @io = io
    end

    def call
      program = lookup("program") or raise PreflightError, "no imported program for #{@source}"
      @io.puts(@dry_run ? "DRY RUN — rolled back" : "LINK MATN")
      total = 0
      ActiveRecord::Base.transaction do
        total = @manifest["texts"].sum { link_text(program, _1) }
        @io.puts("linked #{total} lesson items")
        raise ActiveRecord::Rollback if @dry_run
      end
      total
    end

    private

    def link_text(program, text)
      return 0 unless text["matn"]

      matn = lookup("item:message:#{text.dig('matn', 'message_id')}")
      counts = Hash.new(0)
      text["lessons"].each do |lesson|
        item = lookup("item:message:#{lesson['message_id']}")
        if item.nil? || matn.nil? || item.program_id != program.id
          counts[:missing] += 1
        elsif item.matn_item_id
          counts[:already] += 1
        else
          item.update!(matn_item: matn)
          counts[:linked] += 1
        end
      end
      @io.puts("#{text['key']}: linked #{counts[:linked]}, already linked #{counts[:already]}, not found #{counts[:missing]}")
      counts[:linked]
    end

    def lookup(external_id) = TelegramImportRecord.lookup(@source, external_id)
  end
end
