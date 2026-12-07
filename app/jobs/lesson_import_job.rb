# frozen_string_literal: true

require "ostruct"

class LessonImportJob < ApplicationJob
  include ApplicationHelper
  queue_as :default

  def perform(row_data, domain_id, line_number = nil)
    Rails.logger.info "Processing lesson import for line #{line_number}"

    row = ::OpenStruct.new(row_data)

    if row_data["scholar_id"].present?
      scholar = Scholar.find(row_data["scholar_id"])
    elsif row_data["scholar_full_name"].present?
      scholar = find_or_create_scholar_by_full_name(row_data["scholar_full_name"])
    end

    series = find_or_create_series(row.series_title, scholar,) if row.series_title.present?

    published_at = parse_datetime(row.published_at)

    lesson = Lesson.find_or_create_by!(
      title: row.title,
      description: row.description,
      content_type: row.content_type.presence || "audio",
      series: series,
      youtube_url: row.youtube_url,
      source_url: row.source_url,
      # Without a position the lesson goes to the end of its series, so a
      # re-import must not look it up by a nil position.
      **{ position: parse_integer(row.position) }.compact
    ) do |l|
      l.published    = published_at.present?
      l.published_at = published_at
    end

    if published_at.present? && lesson.published_at.blank?
      lesson.update!(published: true, published_at: published_at)
    end

    lesson.assign_to(Domain.find(domain_id))

    # Handle file attachments
    # attach_from_url(series, :explainable, row.explainable_url) if row.explainable_url.present?
    attach_from_url(lesson, :thumbnail, row.thumbnail_url) if row.thumbnail_url.present?
    attach_from_url(lesson, :audio, row.audio_file_url) if row.audio_file_url.present?
    attach_from_url(lesson, :video, row.video_file_url) if row.video_file_url.present?

    Rails.logger.info "Successfully created/updated lesson: #{lesson.title}"
    lesson
  rescue => e
    Rails.logger.error "Failed to process lesson import for line #{line_number}: #{e.message}"
    raise e
  end

  private

  def find_or_create_scholar_by_full_name(full_name)
    return nil if full_name.blank?

    Scholar.find_or_create_by!(full_name: full_name.strip) do |s|
      s.published = true
      s.published_at = Time.current
    end
  end

  def find_or_create_scholar(first_name, last_name)
    return nil if first_name.blank? && last_name.blank?

    Scholar.find_or_create_by!(
      first_name: first_name&.strip,
      last_name: last_name&.strip
    ) do |s|
      s.published = true
      s.published_at = Time.current
    end
  end

  def find_or_create_series(title, scholar)
    return nil if title.blank? || scholar.nil?
    Series.find_or_create_by!(title: title.strip, scholar: scholar)
  rescue
    nil
  end
end
