require "csv"

module Programs
  # Sets `program_items.matn_page` from a reviewed CSV (text_key,n,page,verified)
  # kept next to the import manifest. Lessons are resolved through the program
  # items the import mapped (TelegramImportRecord "item:message:<id>"), never by
  # position. Only rows marked verified=yes are applied, only on lessons linked to
  # their text's matn, and an existing page is kept unless `force`. A row naming a
  # lesson the manifest or the import does not know refuses the whole file.
  class MatnPageApplier
    class Invalid < StandardError; end

    def initialize(csv_path, manifest_path: File.join(File.dirname(csv_path), "manifest.json"),
                   force: false, dry_run: false, out: $stdout)
      @csv_path = csv_path
      @manifest = JSON.parse(File.read(manifest_path))
      @force = force
      @dry_run = dry_run
      @out = out
    end

    def call
      rows = CSV.read(@csv_path, headers: true).map(&:to_h)
      plans = rows.map { plan(_1) }
      counts = Hash.new { |h, k| h[k] = Hash.new(0) }

      ActiveRecord::Base.transaction do
        plans.each do |plan|
          counts[plan[:text_key]][apply(plan)] += 1
        end
        raise ActiveRecord::Rollback if @dry_run
      end

      counts.each { |key, c| @out.puts "#{key}: #{summary(c)}" }
      @out.puts "dry run: nothing written" if @dry_run
      counts
    end

    private

    def plan(row)
      text = texts.fetch(row["text_key"]) { raise Invalid, "unknown text #{row['text_key']}" }
      n = integer(row, "n")
      lesson = text["lessons"].find { _1["n"] == n } or raise Invalid, "#{row['text_key']}: no lesson #{n} in the manifest"
      item = mapped_item(lesson["message_id"]) or raise Invalid, "#{row['text_key']} #{n}: lesson not imported"
      { text_key: text["key"], item: item, matn: mapped_item(text.dig("matn", "message_id")),
        page: integer(row, "page"), verified: row["verified"].to_s.strip == "yes" }
    end

    def integer(row, column)
      Integer(row[column], 10)
    rescue ArgumentError, TypeError
      raise Invalid, "#{row['text_key']}: #{column} #{row[column].inspect} is not a number"
    end

    def apply(plan)
      item = plan[:item]
      return :unverified unless plan[:verified]
      return :unlinked if plan[:matn].nil? || item.matn_item_id != plan[:matn].id
      return :unchanged if item.matn_page == plan[:page]
      return :kept if item.matn_page && !@force

      item.update!(matn_page: plan[:page])
      :set
    end

    def summary(counts)
      labels = { set: "set", kept: "kept", unchanged: "unchanged", unverified: "unverified", unlinked: "not linked to its matn" }
      labels.filter_map { |key, label| "#{counts[key]} #{label}" if counts[key].positive? }.join(", ")
    end

    def mapped_item(message_id)
      record = TelegramImportRecord.lookup(@manifest.fetch("source"), "item:message:#{message_id}")
      record if record.is_a?(ProgramItem)
    end

    def texts
      @texts ||= @manifest.fetch("texts").index_by { _1["key"] }
    end
  end
end
