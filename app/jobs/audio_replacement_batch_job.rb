# frozen_string_literal: true

require "csv"

class AudioReplacementBatchJob < ApplicationJob
  queue_as :default

  def perform(csv_path, model_type, skip_processed: true, source_url_column: "source_url")
    @start_time = Time.current
    @csv_path = csv_path
    @model_type = model_type
    @skip_processed = skip_processed
    @source_url_column = source_url_column
    @stats = {
      total_rows: 0,
      matched: 0,
      skipped_not_found: 0,
      skipped_processed: 0,
      enqueued: 0,
      errors: 0,
      csv_path: csv_path
    }

    # Resolve CSV path
    resolved_path = resolve_csv_path(csv_path)

    unless File.exist?(resolved_path)
      Rails.logger.error "[AudioReplacementBatch] CSV file not found: #{resolved_path}"
      return @stats
    end

    # Read and parse CSV
    csv_content = File.read(resolved_path, encoding: "UTF-8")
    csv_data = CSV.parse(csv_content, headers: true)

    total_csv_rows = csv_data.size
    Rails.logger.info "[AudioReplacementBatch] Starting batch for #{csv_path} (#{total_csv_rows} rows) targeting #{model_type} records"
    Rails.logger.info "[AudioReplacementBatch] Configuration: skip_processed=#{skip_processed}, source_url_column=#{source_url_column}"

    # Process each row
    csv_data.each.with_index(2) do |row, line_number|
      @stats[:total_rows] += 1
      process_row(row, line_number)

      # Log progress every 100 rows
      if @stats[:total_rows] % 100 == 0
        Rails.logger.info "[AudioReplacementBatch] Progress: #{@stats[:total_rows]}/#{total_csv_rows} rows processed, #{@stats[:enqueued]} jobs enqueued"
      end
    end

    print_stats_report
    @stats
  rescue => e
    duration = Time.current - @start_time
    Rails.logger.error "[AudioReplacementBatch] ✗ Failed to process CSV after #{duration.round(1)}s: #{e.class.name} - #{e.message}"
    Rails.logger.error "[AudioReplacementBatch] Backtrace: #{e.backtrace.first(5).join(' | ')}"
    raise
  end

  private

  def resolve_csv_path(path)
    # If path is absolute, use it as-is
    return path if Pathname.new(path).absolute?

    # Otherwise, prepend Rails.root
    Rails.root.join(path).to_s
  end

  def process_row(row, line_number)
    source_url = row[@source_url_column]&.strip
    audio_url = row["audio_url"]&.strip

    # Skip if either URL is blank
    if source_url.blank? || audio_url.blank?
      Rails.logger.debug "[AudioReplacementBatch] Line #{line_number}: Skipping row with blank URLs"
      return
    end

    # Find record by source_url
    record = @model_type.constantize.find_by(source_url: source_url)

    if record.nil?
      @stats[:skipped_not_found] += 1
      Rails.logger.warn "[AudioReplacementBatch] Line #{line_number}: ✗ No #{@model_type} found with source_url: #{source_url}"
      return
    end

    @stats[:matched] += 1

    # Skip if already processed
    if @skip_processed && record.sync_audio_fixed?
      @stats[:skipped_processed] += 1
      Rails.logger.debug "[AudioReplacementBatch] Line #{line_number}: ⊘ Skipping #{@model_type}##{record.id} '#{record.title}' (already fixed)"
      return
    end

    # Enqueue replacement job
    AudioReplacementJob.perform_later(@model_type, record.id, audio_url, line_number)
    @stats[:enqueued] += 1
    Rails.logger.info "[AudioReplacementBatch] Line #{line_number}: → Enqueued #{@model_type}##{record.id} '#{record.title}'"
  rescue => e
    @stats[:errors] += 1
    Rails.logger.error "[AudioReplacementBatch] Line #{line_number}: ✗ Error processing row: #{e.class.name} - #{e.message}"
    Rails.logger.error "[AudioReplacementBatch] Line #{line_number}: source_url=#{source_url}, audio_url=#{audio_url}"
  end

  def print_stats_report
    duration = Time.current - @start_time

    puts "=" * 70
    puts "AUDIO REPLACEMENT BATCH REPORT"
    puts "=" * 70
    puts
    puts "CSV File:          #{@stats[:csv_path]}"
    puts "Model Type:        #{@model_type}"
    puts "Skip Processed:    #{@skip_processed}"
    puts "Source URL Column: #{@source_url_column}"
    puts "Duration:          #{duration.round(1)}s"
    puts
    puts "-" * 70
    puts "RESULTS:"
    puts "-" * 70
    puts "  Total rows:          #{@stats[:total_rows]}"
    puts "  Matched records:     #{@stats[:matched]}"
    puts "  Skipped (not found): #{@stats[:skipped_not_found]}"
    puts "  Skipped (processed): #{@stats[:skipped_processed]}"
    puts "  Jobs enqueued:       #{@stats[:enqueued]}"
    puts "  Errors:              #{@stats[:errors]}"
    puts
    puts "=" * 70

    Rails.logger.info "[AudioReplacementBatch] ✓ Completed in #{duration.round(1)}s: #{@stats[:enqueued]} jobs enqueued, #{@stats[:skipped_not_found]} not found, #{@stats[:skipped_processed]} already processed, #{@stats[:errors]} errors"
  end
end
