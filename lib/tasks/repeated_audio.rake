# frozen_string_literal: true

namespace :audio do
  desc "Trim final_audio files that play the recording twice (dry run unless APPLY=1)"
  # ROWS: one "Model,id,blob_id,checksum,split" per line (or space separated),
  # from a RepeatedAudioDetector scan of the same blobs. FILE: a CSV of the same.
  # LIMIT: stop after this many rows were planned or trimmed (skips don't count).
  task trim_repeated: :environment do
    require "csv"

    models = { "Lesson" => Lesson, "Lecture" => Lecture, "Fatwa" => Fatwa }
    apply = ENV["APPLY"] == "1"
    text = ENV["FILE"].present? ? File.read(ENV["FILE"]) : ENV.fetch("ROWS", "")
    rows = text.split(/\s+/).reject(&:blank?).map { |line| CSV.parse_line(line) }
    abort "No rows: pass ROWS or FILE" if rows.empty?

    puts "#{rows.size} rows (#{apply ? 'APPLY' : 'dry run, nothing written'})"
    counts = Hash.new(0)
    saved = 0
    limit = ENV["LIMIT"]&.to_i
    rows.each do |model, id, blob_id, checksum, split|
      break if limit && counts[:planned] + counts[:trimmed] >= limit

      klass = models[model]
      record = klass&.find_by(id:)
      unless record
        counts[:refused] += 1
        puts "#{model} #{id}: refused, no such record"
        next
      end

      result = RepeatedAudioTrimmer.new(record, blob_id:, checksum:, split:, dry_run: !apply).call
      counts[result.status] += 1
      detail = result.new_duration ? " #{result.old_duration.round(1)} s -> #{result.new_duration.round(1)} s" : ""
      detail += " (blob #{result.old_blob_id} -> #{result.new_blob_id})" if result.new_blob_id
      puts "#{model} #{id}: #{result.message}#{detail}"
      saved += result.old_duration - result.new_duration if result.new_duration
    rescue StandardError => e
      counts[:error] += 1
      puts "#{model} #{id}: error #{e.class}: #{e.message.lines.first}"
    end

    puts "Done: #{counts.sort.map { |status, n| "#{status} #{n}" }.join(', ')}; #{(saved / 3600).round(1)} h of repeated audio"
  end
end
