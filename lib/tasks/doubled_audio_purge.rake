# frozen_string_literal: true

namespace :audio do
  desc "Delete the doubled audio that trimmed records no longer serve (dry run unless APPLY=1)"
  # Without ROWS: lists eligible records as rows, with the keys to check in the
  # media backup. ROWS: "Model,id,doubled_blob_id,audio_blob_id" (audio blank
  # when there is none), for records whose keys are in the backup.
  # GRACE_DAYS overrides the wait after serving the trimmed copy; LIMIT caps the list.
  task purge_doubled: :environment do
    require "csv"

    models = { "Lesson" => Lesson, "Lecture" => Lecture, "Fatwa" => Fatwa }
    grace = ENV["GRACE_DAYS"].present? ? ENV["GRACE_DAYS"].to_f.days : DoubledAudioPurger::GRACE
    apply = ENV["APPLY"] == "1"

    if ENV["ROWS"].blank?
      abort "APPLY needs ROWS of records whose keys are in the backup" if apply
      limit = ENV.fetch("LIMIT", 500).to_i
      models.each_value do |klass|
        DoubledAudioPurger.eligible(klass, grace:).limit(limit).includes(doubled_final_audio_attachment: :blob, audio_attachment: :blob).each do |record|
          doubled = record.doubled_final_audio.blob
          audio = record.audio.attached? ? record.audio.blob : nil
          puts "ROW #{[ klass.name, record.id, doubled.id, audio&.id ].join(',')}"
          [ doubled, audio ].compact.each { |b| puts "KEY #{b.service_name}\t#{b.byte_size}\t#{b.key}" }
        end
      end
      next
    end

    rows = ENV["ROWS"].split(/\s+/).reject(&:blank?).map { |line| CSV.parse_line(line) }
    puts "#{rows.size} rows (#{apply ? 'APPLY: deleting' : 'dry run, nothing deleted'})"
    counts = Hash.new(0)
    rows.each do |model, id, doubled_blob_id, audio_blob_id|
      record = models[model]&.find_by(id:)
      result =
        if record
          DoubledAudioPurger.new(record, doubled_blob_id:, audio_blob_id:, grace:, dry_run: !apply).call
        else
          DoubledAudioPurger::Outcome.new(status: :refused, message: "no such record", keys: [])
        end
      counts[result.status] += 1
      puts "#{model} #{id}: #{result.message} #{result.keys.join(' ')}"
    rescue StandardError => e
      counts[:error] += 1
      puts "#{model} #{id}: error #{e.class}: #{e.message.lines.first}"
    end
    puts "Done: #{counts.sort.map { |status, n| "#{status} #{n}" }.join(', ')}"
  end
end
