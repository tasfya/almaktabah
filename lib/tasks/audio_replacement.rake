# frozen_string_literal: true

namespace :audio do
  desc "Replace duplicate audio from Mimham CSV files"
  task :replace_from_csv, [ :csv_path, :model_type ] => :environment do |_task, args|
    csv_path = args[:csv_path]
    model_type = args[:model_type]

    # Validate arguments
    if csv_path.blank?
      puts "Error: CSV path is required"
      puts ""
      puts "Usage:"
      puts "  rake audio:replace_from_csv[CSV_PATH,MODEL_TYPE]"
      puts ""
      puts "Examples:"
      puts "  rake audio:replace_from_csv[mimham_sermons.csv,Lecture]"
      puts "  rake audio:replace_from_csv[mimham_series_lessons.csv,Lesson]"
      puts "  rake audio:replace_from_csv[lib/data/mimham_khotab.csv,Lecture]"
      exit 1
    end

    if model_type.blank?
      puts "Error: Model type is required (Lecture or Lesson)"
      puts ""
      puts "Usage:"
      puts "  rake audio:replace_from_csv[CSV_PATH,MODEL_TYPE]"
      exit 1
    end

    # Validate model type
    unless %w[Lecture Lesson].include?(model_type)
      puts "Error: Model type must be either 'Lecture' or 'Lesson'"
      exit 1
    end

    # Resolve CSV path
    resolved_path = resolve_csv_path(csv_path)

    unless File.exist?(resolved_path)
      puts "Error: CSV file not found: #{resolved_path}"
      exit 1
    end

    # Get skip_processed option from ENV
    skip_processed = ENV.fetch("SKIP_PROCESSED", "true") == "true"

    # Detect source_url column based on CSV filename
    # mimham_sermons.csv uses "sermon_url", others use "source_url"
    source_url_column = if File.basename(csv_path) == "mimham_sermons.csv"
      "sermon_url"
    else
      "source_url"
    end

    # Allow override via ENV
    source_url_column = ENV.fetch("SOURCE_URL_COLUMN", source_url_column)

    puts ""
    puts "Starting audio replacement from CSV..."
    puts "CSV Path:          #{resolved_path}"
    puts "Model Type:        #{model_type}"
    puts "Skip Processed:    #{skip_processed}"
    puts "Source URL Column: #{source_url_column}"
    puts ""

    # Run the batch job
    stats = AudioReplacementBatchJob.perform_now(
      csv_path,
      model_type,
      skip_processed: skip_processed,
      source_url_column: source_url_column
    )

    puts ""
    puts "Audio replacement batch processing completed!"
    puts ""
  end

  desc "Show audio replacement progress and statistics"
  task replacement_stats: :environment do
    puts "=" * 70
    puts "AUDIO REPLACEMENT STATISTICS"
    puts "=" * 70
    puts ""

    %w[Lecture Lesson].each do |model_type|
      model_class = model_type.constantize

      total = model_class.count
      processing = model_class.sync_processing.count
      audio_fixed = model_class.sync_audio_fixed.count
      audio_matches = model_class.sync_audio_matches.count
      audio_mismatch = model_class.sync_audio_mismatch.count
      nil_status = model_class.where(audio_sync_status: nil).count

      puts "#{model_type}:"
      puts "  Total records:        #{total}"
      puts "  Processing:           #{processing}"
      puts "  Fixed:                #{audio_fixed}"
      puts "  Matches:              #{audio_matches}"
      puts "  Mismatch:             #{audio_mismatch}"
      puts "  Not processed (nil):  #{nil_status}"
      puts ""
    end

    puts "=" * 70
  end

  desc "Find stuck audio replacement jobs (processing for more than 1 hour)"
  task find_stuck_replacements: :environment do
    puts "=" * 70
    puts "STUCK AUDIO REPLACEMENT JOBS"
    puts "=" * 70
    puts ""

    cutoff_time = 1.hour.ago

    %w[Lecture Lesson].each do |model_type|
      model_class = model_type.constantize

      stuck_records = model_class.sync_processing.where("updated_at < ?", cutoff_time)
      count = stuck_records.count

      if count.zero?
        puts "#{model_type}: No stuck records found"
        puts ""
        next
      end

      puts "#{model_type}: #{count} stuck records (processing for more than 1 hour)"
      puts ""
      puts "  #{'ID'.ljust(8)} #{'Updated At'.ljust(20)} Title"
      puts "  #{'-' * 8} #{'-' * 20} #{'-' * 40}"

      stuck_records.limit(20).each do |record|
        puts "  #{record.id.to_s.ljust(8)} #{record.updated_at.strftime('%Y-%m-%d %H:%M:%S').ljust(20)} #{record.title.to_s.truncate(40)}"
      end

      puts "  ... and #{count - 20} more" if count > 20
      puts ""
    end

    puts "=" * 70
    puts ""
    puts "To reset stuck records, run:"
    puts "  Lecture.sync_processing.where('updated_at < ?', 1.hour.ago).update_all(audio_sync_status: nil)"
    puts "  Lesson.sync_processing.where('updated_at < ?', 1.hour.ago).update_all(audio_sync_status: nil)"
    puts ""
  end

  private

  def resolve_csv_path(path)
    # If path is absolute, use it as-is
    return path if Pathname.new(path).absolute?

    # If path is just a filename (no directory separators), check lib/data/ first
    if !path.include?("/") && !path.include?("\\")
      lib_data_path = Rails.root.join("lib", "data", path).to_s
      return lib_data_path if File.exist?(lib_data_path)
    end

    # Otherwise, prepend Rails.root
    Rails.root.join(path).to_s
  end
end
