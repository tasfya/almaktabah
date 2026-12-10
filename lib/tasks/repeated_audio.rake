# frozen_string_literal: true

namespace :audio do
  desc "Trim final_audio files that play the recording twice (dry run; STAGE=1 uploads; RESTAGE=1 uploads over an unserved copy; APPLY=1 serves staged copies)"
  # ROWS: one "Model,id,blob_id,checksum,split" per line (or space separated),
  # from a RepeatedAudioDetector scan of the same blobs. FILE: a CSV of the same.
  # LIMIT: stop after this many rows were planned, staged or trimmed (skips don't count).
  # KEEP=second: keep the second copy, from the split to the end, when the first is cut short.
  task trim_repeated: :environment do
    require "csv"

    models = { "Lesson" => Lesson, "Lecture" => Lecture, "Fatwa" => Fatwa }
    abort "STAGE and APPLY are separate steps: stage, listen, then apply" if ENV["APPLY"] == "1" && ENV["STAGE"] == "1"
    restage = ENV["RESTAGE"] == "1"
    abort "KEEP is first or second" unless ENV.fetch("KEEP", "first").in?(%w[first second])
    keep = ENV.fetch("KEEP", "first").to_sym
    abort "RESTAGE replaces a staged copy; APPLY serves it in a separate step" if restage && ENV["APPLY"] == "1"
    mode = if ENV["APPLY"] == "1" then :apply elsif ENV["STAGE"] == "1" || restage then :stage else :dry_run end
    text = ENV["FILE"].present? ? File.read(ENV["FILE"]) : ENV.fetch("ROWS", "")
    rows = text.split(/\s+/).reject(&:blank?).map { |line| CSV.parse_line(line) }
    abort "No rows: pass ROWS or FILE" if rows.empty?

    puts "#{rows.size} rows (#{{ apply: 'APPLY', stage: 'STAGE: upload only, nothing served', dry_run: 'dry run, nothing written' }[mode]})"
    counts = Hash.new(0)
    saved = 0
    limit = ENV["LIMIT"]&.to_i
    rows.each do |model, id, blob_id, checksum, split|
      break if limit && counts.values_at(:planned, :staged, :trimmed).sum >= limit

      klass = models[model]
      record = klass&.find_by(id:)
      unless record
        counts[:refused] += 1
        puts "#{model} #{id}: refused, no such record"
        next
      end

      result = RepeatedAudioTrimmer.new(record, blob_id:, checksum:, split:, mode:, restage:, keep:).call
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

  desc "Serve the doubled original again for trimmed records, so they can be cut again (dry run; APPLY=1 reverts)"
  # ROWS: one "Model,id,doubled_blob_id" per line (more columns are ignored).
  task revert_trimmed: :environment do
    require "csv"

    models = { "Lesson" => Lesson, "Lecture" => Lecture, "Fatwa" => Fatwa }
    dry_run = ENV["APPLY"] != "1"
    rows = ENV.fetch("ROWS", "").split(/\s+/).reject(&:blank?).map { |line| CSV.parse_line(line) }
    abort "No rows: pass ROWS" if rows.empty?

    puts "#{rows.size} rows (#{dry_run ? 'dry run, nothing written' : 'APPLY'})"
    counts = Hash.new(0)
    rows.each do |model, id, blob_id|
      record = models[model]&.find_by(id:)
      unless record
        counts[:refused] += 1
        puts "#{model} #{id}: refused, no such record"
        next
      end

      result = RepeatedAudioTrimmer.revert(record, blob_id:, dry_run:)
      counts[result.status] += 1
      detail = result.old_blob_id ? " (blob #{result.old_blob_id} -> #{result.new_blob_id})" : ""
      puts "#{model} #{id}: #{result.message}#{detail}"
    end
    puts "Done: #{counts.sort.map { |status, n| "#{status} #{n}" }.join(', ')}"
  end
end
