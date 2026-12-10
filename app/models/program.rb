class Program < ApplicationRecord
  include Sluggable
  include Publishable
  include DomainAssignable

  has_many :cohorts, dependent: :destroy
  has_many :program_items, -> { order(:position) }, dependent: :destroy, inverse_of: :program
  has_many :exams, dependent: :destroy

  # Declared in the order the programs page shows the tracks: the most
  # accessible first.
  enum :track, { ashbal: 0, aqeedah: 1, fiqh: 2, tafsir: 3, seerah: 4, tazkiyah: 5, hadith: 6, seasonal: 7 },
       validate: { allow_nil: true }

  validates :title, presence: true
  before_destroy :keep_while_enrolled, prepend: true
  validates :pass_mark, numericality: { only_integer: true, in: 0..100 }
  validates :level, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true

  # [track, programs] pairs in track order, programs without a track last.
  # Within a track: by level (unlevelled last), then by the next cohort to start, then by title.
  def self.grouped_by_track(programs)
    programs.sort_by { |program| [ program.level || Float::INFINITY, program.next_open_cohort&.starts_on&.jd || Float::INFINITY, program.title ] }
            .group_by(&:track)
            .sort_by { |track, _| track ? tracks[track] : tracks.size }
  end

  def next_open_cohort
    cohorts.sort_by(&:starts_on).find(&:enrollment_open?)
  end

  def scholars
    Scholar.where(id: Series.where(id: Lesson.where(id: program_items.lesson.where(hidden: false).select(:lesson_id)).select(:series_id)).select(:scholar_id))
  end

  private

  # Runs before the cohorts cascade, whose own restriction would abort the
  # destroy without an error on the program.
  def keep_while_enrolled
    return unless Enrollment.joins(:cohort).where(cohorts: { program_id: id }).exists?

    errors.add(:base, :has_enrollments)
    throw :abort
  end
end
