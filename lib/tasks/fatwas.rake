namespace :fatwas do
  desc "Transcribe fatwas without a slug (or IDS=1,2,3, with MODEL=Lesson for lessons) with ElevenLabs into " \
       "transcription_json. Already transcribed ones are skipped. Dry run (lists ids and estimated credits) unless DRY_RUN=0."
  task transcribe_untitled: :environment do
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    model_name = ENV.fetch("MODEL", "Fatwa")
    model = { "Fatwa" => Fatwa, "Lesson" => Lesson }.fetch(model_name).unscoped
    scope = if ENV["IDS"].present?
      model.where(id: ENV["IDS"].split(","))
    elsif model_name == "Fatwa"
      model.where(slug: [ nil, "" ])
    else
      abort "MODEL=#{model_name} needs IDS"
    end
    without_audio = scope.where.missing(:final_audio_attachment).pluck(:id)
    puts "skipped, no final_audio: #{without_audio.join(',')}" if without_audio.any?
    records = scope.where(transcription_json: [ nil, "" ]).joins(:final_audio_attachment)
      .includes(final_audio_attachment: :blob).order(:id).to_a
    total = records.sum { ElevenLabsCreditSpendJob.estimated_credits(_1) }
    puts "#{records.size} records to transcribe, about #{total} credits"
    if dry_run
      records.each { puts "#{_1.class.name.downcase} #{_1.id}: about #{ElevenLabsCreditSpendJob.estimated_credits(_1)} credits" }
      puts "(dry run: nothing sent)"
      next
    end

    client = ElevenLabs::Client.new
    failed = []
    records.each do |record|
      response = nil
      response = client.transcribe(audio_url: ElevenLabsCreditSpendJob.audio_url(record))
      record.update_columns(transcription_json: ElevenLabs::TranscriptFormatter.new(response).to_json, updated_at: Time.current)
      Typesense::TypesenseJob.perform_later(record, "typesense_index!") if record.respond_to?(:typesense_index!)
      puts "#{record.class.name.downcase} #{record.id}: #{response['text'].to_s.strip.size} characters"
    rescue ElevenLabs::Client::QuotaExceeded => e
      abort "stopped at #{record.id}: #{e.message}"
    rescue StandardError => e
      failed << record.id
      billed = " (billed, not saved: transcription_id=#{response['transcription_id']})" if response
      puts "#{record.id} failed: #{e.class}: #{e.message}#{billed}"
    end
    # A request that timed out after ElevenLabs accepted it is billed too: check failed ids before re-running them.
    puts "done, #{failed.size} failed#{": #{failed.join(',')}" if failed.any?}"
  end

  desc "Set fatwa titles from a reviewed CSV (fatwa_id,current_title,new_title[,publish]); a new slug follows each " \
       "title. A row with publish=1 is also published; others keep their state. Dry run (rolled back) unless DRY_RUN=0."
  task :apply_titles, [ :csv_path ] => :environment do |_, args|
    require "csv"
    path = args[:csv_path].presence || abort("usage: bin/rails 'fatwas:apply_titles[data/fixes/<file>.csv]'")
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    rows = CSV.read(path, headers: true)
    ActiveRecord::Base.transaction do
      rows.each do |row|
        fatwa = Fatwa.find(row["fatwa_id"])
        if fatwa.title.to_s != row["current_title"].to_s
          raise ActiveRecord::RecordInvalid.new(fatwa), "fatwa #{fatwa.id} changed since the CSV was written: «#{fatwa.title}»"
        end
        new_title = row["new_title"].to_s.strip
        raise ActiveRecord::RecordInvalid.new(fatwa), "fatwa #{fatwa.id}: new_title is blank" if new_title.empty?

        was_published = fatwa.published?
        fatwa.update!(title: new_title, published: was_published || row["publish"].to_s.strip == "1")
        raise ActiveRecord::RecordInvalid.new(fatwa), "fatwa #{fatwa.id}: «#{new_title}» gives no slug" if fatwa.slug.blank?

        state = if was_published then " (published)" elsif fatwa.published? then " (now published)" end
        puts "fatwa #{fatwa.id}#{state}: «#{row['current_title']}» → «#{fatwa.title}», slug #{fatwa.slug}"
      end
      raise ActiveRecord::Rollback if dry_run
    end
    puts "#{rows.size} fatwas#{' (dry run: nothing written)' if dry_run}"
  rescue ActiveRecord::ActiveRecordError => e
    abort "refused, nothing written:\n#{e.message}"
  end
end
