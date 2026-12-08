# frozen_string_literal: true

namespace :audio do
  desc "Set stored durations to what the final audio plays (dry run unless APPLY=1)"
  # MODELS: Lesson,Lecture (default both). IDS: only these ids. THREADS: parallel
  # measurements (default 8). OUT: CSV report, the revert data of an APPLY run;
  # it must not exist yet.
  task fix_durations: :environment do
    require "csv"

    allowed = { "Lesson" => Lesson, "Lecture" => Lecture }
    models = ENV.fetch("MODELS", "Lesson,Lecture").split(",").map { |name| allowed.fetch(name) }
    ids = ENV["IDS"]&.split(",")&.map(&:to_i)
    apply = ENV["APPLY"] == "1"
    threads = ENV.fetch("THREADS", "8").to_i
    out = ENV.fetch("OUT") { Rails.root.join("tmp", "fix_durations-#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}.csv").to_s }
    abort "#{out} exists; pick another OUT so an earlier report is kept" if File.exist?(out)

    # Where ffprobe reads the header: the file itself on disk services, else
    # the public URL that listeners get, its key encoded for ffmpeg's HTTP client.
    header_source = lambda do |record, blob|
      next blob.service.path_for(blob.key) if blob.service.respond_to?(:path_for)

      url = record.attachment_url(record.final_audio)
      next url unless url.end_with?(blob.key)

      url.delete_suffix(blob.key) + blob.key.split("/").map { ERB::Util.url_encode(_1) }.join("/")
    end

    queue = Queue.new
    models.each do |klass|
      scope = klass.joins(:final_audio_attachment).includes(final_audio_attachment: :blob)
      scope = scope.where(id: ids) if ids
      scope.find_each do |record|
        blob = record.final_audio.blob
        queue << [ klass, record.id, record.duration, blob, header_source.call(record, blob) ]
      end
    end
    total = queue.size
    puts "#{total} records (#{apply ? 'APPLY' : 'dry run, nothing written'}); report: #{out}"

    # Workers only run ffmpeg and download; every database read and write
    # stays in this thread.
    results = Queue.new
    workers = Array.new(threads) do
      Thread.new do
        loop do
          job = queue.pop(true)
          blob = job[3]
          results << begin
            header = AudioDuration.header(job.last)
            seconds = if header.estimated || header.seconds.nil?
              blob.open { |file| AudioDuration.decoded(file.path) }
            else
              header.seconds
            end
            [ job, seconds, nil ]
          rescue StandardError => e
            [ job, nil, "#{e.class}: #{e.message.lines.first.to_s.strip}" ]
          end
        end
      rescue ThreadError # queue drained
      end
    end

    counts = Hash.new(0)
    CSV.open(out, "w") do |csv|
      csv.to_io.sync = true
      csv << %w[model id blob_id old new status message]
      total.times do |i|
        (klass, id, old, blob, _source), seconds, error = results.pop
        new = seconds&.to_i
        status = if error || !new.positive? then :error
        elsif old.to_i.positive? && (old - seconds).abs < 2 then :ok
        else :changed
        end

        if status == :changed && apply
          begin
            record = klass.find_by(id:)
            if record&.final_audio&.blob&.id == blob.id
              record.update_column(:duration, new)
              Typesense::TypesenseJob.perform_later(record, "typesense_index!") if record.is_a?(Lecture)
            else
              status = :blob_changed
            end
          rescue StandardError => e
            status = :error
            error = "#{e.class}: #{e.message.lines.first.to_s.strip}"
          end
        end

        counts[status] += 1
        csv << [ klass.name, id, blob.id, old, (new unless status == :error), status, error ] unless status == :ok
        puts "#{i + 1}/#{total} #{counts.sort.map { |s, n| "#{s} #{n}" }.join(', ')}" if ((i + 1) % 1000).zero?
      end
    end
    workers.each(&:join)

    puts "Done: #{counts.sort.map { |s, n| "#{s} #{n}" }.join(', ')}#{' (dry run: changed rows were not written)' unless apply}"
  end
end
