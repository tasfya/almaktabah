require "csv"

module Lessons
  # Unpublishes lessons that are copies of another lesson's recording, from a
  # reviewed CSV (lesson_id, current_series_id, duplicate_of_id, how). Each
  # copy keeps its row and audio, records the lesson it copies, and its URL
  # 301s there (LessonsController#moved_lesson). Every row is checked before
  # anything is written: the copy must still be in the series the CSV names,
  # and the original must be published, served on a site and not a copy
  # itself, or nothing is written.
  class DuplicateMarking
    class Invalid < StandardError; end

    def initialize(csv_path, dry_run: true, out: $stdout)
      @csv_path = csv_path
      @dry_run = dry_run
      @out = out
    end

    def call
      rows = CSV.read(@csv_path, headers: true)
      copy_ids = rows.map { _1["lesson_id"].to_i }
      raise Invalid, "a lesson appears twice" if copy_ids.uniq.size != copy_ids.size

      lessons = Lesson.unscoped.includes(:series).where(id: copy_ids + rows.map { _1["duplicate_of_id"].to_i }).index_by(&:id)
      ActiveRecord::Base.transaction do
        rows.each { mark(_1, lessons, copy_ids) }
        raise ActiveRecord::Rollback if @dry_run
      end
      @out.puts "#{rows.size} lessons marked as copies and unpublished#{' (dry run: nothing written)' if @dry_run}"
      rows.size
    end

    private

    def mark(row, lessons, copy_ids)
      copy = lessons[row["lesson_id"].to_i] or raise Invalid, "lesson #{row['lesson_id']} not found"
      original = lessons[row["duplicate_of_id"].to_i] or raise Invalid, "lesson #{row['duplicate_of_id']} not found"
      if copy.series_id != row["current_series_id"].to_i
        raise Invalid, "lesson #{copy.id} changed since the CSV was written: series #{copy.series_id} != #{row['current_series_id']}"
      end
      raise Invalid, "lesson #{original.id} is itself listed as a copy" if copy_ids.include?(original.id) || original.duplicate_of_id
      raise Invalid, "lesson #{copy.id} is the original of earlier copies" if Lesson.unscoped.exists?(duplicate_of_id: copy.id)
      unless original.published? && Domain.all.any? { original.served_on?(_1) }
        raise Invalid, "lesson #{original.id}, the original of #{copy.id}, is not served on any site"
      end

      copy.update!(published: false, duplicate_of: original, audio_review_status: :duplicate)
      @out.puts "lesson #{copy.id} (series #{copy.series_id}, position #{copy.position}) → copy of #{original.id} " \
        "(series #{original.series_id}, position #{original.position}, #{row['how']})"
    end
  end
end
