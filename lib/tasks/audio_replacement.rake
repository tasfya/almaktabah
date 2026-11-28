# frozen_string_literal: true

namespace :audio do
  desc "Replace audio for a single record (for testing)"
  task :replace_single, [ :model_type, :record_id ] => :environment do |_task, args|
    require "csv"

    model_type = args[:model_type]
    record_id = args[:record_id]

    # Validate arguments
    if model_type.blank? || record_id.blank?
      puts "Error: Model type and record ID are required"
      puts ""
      puts "Usage:"
      puts "  rake audio:replace_single[MODEL_TYPE,RECORD_ID]"
      puts ""
      puts "Examples:"
      puts "  rake audio:replace_single[Lecture,123]"
      puts "  rake audio:replace_single[Lesson,456]"
      puts ""
      puts "The audio URL will be automatically found from the CSV files."
      exit 1
    end

    # Validate model type
    unless %w[Lecture Lesson].include?(model_type)
      puts "Error: Model type must be either 'Lecture' or 'Lesson'"
      exit 1
    end

    # Find the record
    record = model_type.constantize.find_by(id: record_id)

    if record.nil?
      puts "Error: #{model_type}##{record_id} not found"
      exit 1
    end

    # Check if record has source_url
    if record.source_url.blank?
      puts "Error: #{model_type}##{record_id} has no source_url"
      puts "Cannot find audio URL in CSV without source_url"
      exit 1
    end

    # Find audio_url from CSV files
    result = find_audio_url_from_csv(record.source_url, model_type)

    if result.nil?
      puts "Error: Could not find audio URL for #{model_type}##{record_id}"
      puts "Source URL: #{record.source_url}"
      puts ""
      puts "Searched in all CSV files in lib/data/"
      exit 1
    end

    audio_url = result[:audio_url]
    csv_file = result[:csv_file]

    puts "=" * 70
    puts "TESTING AUDIO REPLACEMENT FOR SINGLE RECORD"
    puts "=" * 70
    puts ""
    puts "Record:        #{model_type}##{record_id}"
    puts "Title:         #{record.title}"
    puts "Source URL:    #{record.source_url}"
    puts "CSV File:      #{csv_file}"
    puts "Audio URL:     #{audio_url}"
    puts ""
    puts "Current Status: #{record.audio_sync_status || 'nil'}"
    puts "Current audio attached: #{record.audio.attached?}"
    puts "Current final_audio attached: #{record.final_audio.attached?}"
    puts ""
    puts "Starting replacement..."
    puts ""

    begin
      # Run the job synchronously (perform_now) so we see immediate results
      AudioReplacementJob.perform_now(model_type, record_id, audio_url, 0)

      # Reload record to see changes
      record.reload

      puts ""
      puts "=" * 70
      puts "REPLACEMENT COMPLETED"
      puts "=" * 70
      puts ""
      puts "New Status: #{record.audio_sync_status}"
      puts "Audio verified at: #{record.audio_verified_at}"
      puts "Audio attached: #{record.audio.attached?}"
      puts "Final audio attached: #{record.final_audio.attached?}"
      puts ""
      puts "✓ Success! Audio has been replaced."
      puts ""
      puts "Note: The final_audio optimization job runs asynchronously."
      puts "Check solid_queue dashboard to monitor AudioOptimizationJob."
      puts ""
    rescue => e
      puts ""
      puts "=" * 70
      puts "ERROR"
      puts "=" * 70
      puts ""
      puts "Failed to replace audio: #{e.message}"
      puts ""
      puts "Backtrace:"
      puts e.backtrace.first(10).join("\n")
      puts ""
      exit 1
    end
  end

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

  desc "Find a test record with audio from CSV (for testing replace_single)"
  task :find_test_record, [ :csv_path, :model_type ] => :environment do |_task, args|
    require "csv"

    csv_path = args[:csv_path] || "mimham_sermons.csv"
    model_type = args[:model_type] || "Lecture"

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

    # Detect source_url column
    source_url_column = if File.basename(csv_path) == "mimham_sermons.csv"
      "sermon_url"
    else
      "source_url"
    end

    puts "Searching for a good test record..."
    puts ""

    # Read CSV and find a matching record
    csv_content = File.read(resolved_path, encoding: "UTF-8")
    csv_data = CSV.parse(csv_content, headers: true)

    found = false
    csv_data.first(20).each do |row|
      source_url = row[source_url_column]&.strip
      audio_url = row["audio_url"]&.strip

      next if source_url.blank? || audio_url.blank?

      record = model_type.constantize.find_by(source_url: source_url)
      next if record.nil?

      puts "=" * 70
      puts "FOUND TEST RECORD"
      puts "=" * 70
      puts ""
      puts "ID:          #{record.id}"
      puts "Title:       #{record.title}"
      puts "Source URL:  #{source_url}"
      puts "Audio URL:   #{audio_url}"
      puts ""
      puts "Current Status: #{record.audio_sync_status || 'not processed'}"
      puts "Audio attached: #{record.audio.attached?}"
      puts "Final audio attached: #{record.final_audio.attached?}"
      puts ""
      puts "To test audio replacement, run:"
      puts ""
      puts "  rake audio:replace_single[#{model_type},#{record.id}]"
      puts ""
      puts "=" * 70

      found = true
      break
    end

    unless found
      puts "No matching records found in the first 20 rows of CSV"
    end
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

  def find_audio_url_from_csv(source_url, model_type)
    require "csv"

    # List of CSV files to search
    csv_files = if model_type == "Lecture"
      [ "mimham_sermons.csv", "mimham_khotab.csv", "mimham_mohad.csv" ]
    else
      [ "mimham_series_lessons.csv" ]
    end

    csv_files.each do |csv_file|
      csv_path = Rails.root.join("lib", "data", csv_file).to_s
      next unless File.exist?(csv_path)

      # Detect source_url column name
      source_url_column = if csv_file == "mimham_sermons.csv"
        "sermon_url"
      else
        "source_url"
      end

      begin
        csv_content = File.read(csv_path, encoding: "UTF-8")
        csv_data = CSV.parse(csv_content, headers: true)

        csv_data.each do |row|
          row_source_url = row[source_url_column]&.strip
          next if row_source_url.blank?

          if row_source_url == source_url
            audio_url = row["audio_url"]&.strip
            if audio_url.present?
              return { audio_url: audio_url, csv_file: csv_file }
            end
          end
        end
      rescue => e
        Rails.logger.warn "Error reading #{csv_file}: #{e.message}"
      end
    end

    nil
  end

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
