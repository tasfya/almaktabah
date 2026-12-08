# frozen_string_literal: true

namespace :audio do
  desc "Set stored durations to what the final audio plays (dry run unless APPLY=1)"
  # MODELS: Lesson,Lecture (default both). IDS: only these ids. THREADS: parallel
  # measurements (default 8). OUT: CSV report, the revert data of an APPLY run.
  task fix_durations: :environment do
    require "csv"

    allowed = { "Lesson" => Lesson, "Lecture" => Lecture }
    models = ENV.fetch("MODELS", "Lesson,Lecture").split(",").map { |name| allowed.fetch(name) }
    ids = ENV["IDS"]&.split(",")&.map(&:to_i)
    apply = ENV["APPLY"] == "1"
    threads = ENV.fetch("THREADS", "8").to_i
    out = ENV.fetch("OUT") { Rails.root.join("tmp", "fix_durations-#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}.csv").to_s }

    source = lambda do |blob|
      service = blob.service
      service.respond_to?(:path_for) ? service.path_for(blob.key) : blob.url
    end

    queue = Queue.new
    models.each do |klass|
      scope = klass.joins(:final_audio_attachment).includes(final_audio_attachment: :blob)
      scope = scope.where(id: ids) if ids
      scope.find_each do |record|
        blob = record.final_audio.blob
        queue << [ klass, record.id, record.duration, blob.id, source.call(blob) ]
      end
    end
    total = queue.size
    puts "#{total} records (#{apply ? 'APPLY' : 'dry run, nothing written'}); report: #{out}"

    results = Queue.new
    workers = Array.new(threads) do
      Thread.new do
        loop do
          job = queue.pop(true)
          results << begin
            [ job, AudioDuration.measure(job.last), nil ]
          rescue StandardError => e
            [ job, nil, e.message.lines.first.to_s.strip ]
          end
        end
      rescue ThreadError # queue drained
      end
    end

    counts = Hash.new(0)
    CSV.open(out, "w") do |csv|
      csv << %w[model id blob_id old new status message]
      total.times do |i|
        (klass, id, old, blob_id, _source), seconds, error = results.pop
        new = seconds&.to_i
        status = if error then :error
        elsif !new.positive? then :error
        elsif old.to_i.positive? && (old - seconds).abs < 2 then :ok
        else :changed
        end

        if status == :changed && apply
          record = klass.find_by(id:)
          if record&.final_audio&.blob&.id == blob_id
            record.update_column(:duration, new)
            Typesense::TypesenseJob.perform_later(record, "typesense_index!") if record.is_a?(Lecture)
          else
            status = :blob_changed
          end
        end

        counts[status] += 1
        csv << [ klass.name, id, blob_id, old, (new unless status == :error), status, error ] unless status == :ok
        puts "#{i + 1}/#{total} #{counts.sort.map { |s, n| "#{s} #{n}" }.join(', ')}" if ((i + 1) % 1000).zero?
      end
    end
    workers.each(&:join)

    puts "Done: #{counts.sort.map { |s, n| "#{s} #{n}" }.join(', ')}#{' (dry run: changed rows were not written)' unless apply}"
  end
end
