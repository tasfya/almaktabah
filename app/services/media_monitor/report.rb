# frozen_string_literal: true

module MediaMonitor
  # The current list of published records whose media fails, as rows and as
  # the body of the monitor's GitHub issue.
  class Report
    Row = Data.define(:check, :record, :state) do
      def label = "#{record.class.name} #{record.id}"
    end

    MAX_BODY = 60_000

    def initialize(auto_hide: Run.auto_hide?)
      @auto_hide = auto_hide
    end

    # Records unpublished by a human are left out: nobody sees them.
    def rows
      @rows ||= MediaCheck.failing.includes(:record).order(:status, :first_failed_at, :id).filter_map do |check|
        record = check.record
        next unless record && (record.published? || check.hidden_at)

        Row.new(check:, record:, state: state(check, record))
      end
    end

    def body
      broken, partial = rows.partition { _1.check.status == "broken" }
      lines = [
        "Kept up to date by the media monitor (`MediaMonitorJob`); edits here are overwritten.",
        "",
        "Mode: **#{@auto_hide ? "auto-hide" : "report-only (nothing is hidden)"}**.",
        "",
        "- #{broken.size} records where nothing plays (#{broken.count { _1.check.hidden_at }} unpublished by the monitor)",
        "- #{partial.size} records partly broken: something plays, something doesn't#{embeds_hidden_note(partial)}",
        "",
        "| Record | Page | What failed | Since | State |",
        "|---|---|---|---|---|"
      ]
      shown = 0
      rows.each do |row|
        line = table_line(row)
        break if lines.sum(&:size) + line.size > MAX_BODY - 200

        lines << line
        shown += 1
      end
      lines << "" << "…and #{rows.size - shown} more: `bin/rails media_monitor:report` lists them all." if shown < rows.size
      lines.join("\n")
    end

    def table_line(row)
      problems = row.check.problems.map { "#{_1["media"]}: #{_1["reason"]}" }.join("; ")
      "| [#{row.label}](#{avo_url(row.record)}) | #{page_link(row.record)} | #{problems.gsub("|", "\\|")} | #{row.check.first_failed_at&.to_date} | #{row.state} |"
    end

    def to_csv
      require "csv"
      CSV.generate do |csv|
        csv << %w[record_type record_id status problems first_failed_at failures state page]
        rows.each do |row|
          csv << [ row.record.class.name, row.record.id, row.check.status,
                   row.check.problems.map { "#{_1["media"]}: #{_1["reason"]}" }.join("; "),
                   row.check.first_failed_at&.iso8601, row.check.failures, row.state, page_url(row.record) ]
        end
      end
    end

    private

    def state(check, record)
      if check.hidden_at
        "unpublished by the monitor"
      elsif check.status == "broken"
        if @auto_hide
          check.failures >= 2 ? "unpublished at next check" : "unpublished if the next check fails too"
        else
          check.failures >= 2 ? "would be unpublished" : "would be unpublished if the next check fails too"
        end
      elsif record.try(:youtube_hidden_at)
        "YouTube embed hidden"
      else
        "partly broken"
      end
    end

    def embeds_hidden_note(partial)
      hidden = partial.count { _1.record.try(:youtube_hidden_at) }
      hidden.positive? ? " (#{hidden} YouTube embeds hidden)" : ""
    end

    def page_link(record)
      url = page_url(record)
      url ? "[page](#{url})" : ""
    end

    # Same paths as ApplicationHelper#resource_path_for, whose helper proxy
    # has no routes outside a request.
    def page_url(record)
      routes = Rails.application.routes.url_helpers
      path = case record
      when Lesson then routes.series_lesson_path(record.scholar, record.series, record)
      when Lecture then routes.lecture_path(record.scholar, record, kind: record.kind_for_url)
      when Fatwa then routes.fatwa_path(record.scholar, record)
      end
      host ? "https://#{host}#{path}" : path
    rescue StandardError => e
      Rails.logger.warn("[MediaMonitor] no page URL for #{record.class.name}##{record.id}: #{e.class}")
      nil
    end

    def avo_url(record)
      "https://#{host}/avo/resources/#{record.class.model_name.route_key}/#{record.id}"
    end

    def host
      @host ||= Domain.find_by(name: Domain::ILM_NAME)&.host || Domain.find_by(is_default: true)&.host
    end
  end
end
