class Cohort < ApplicationRecord
  belongs_to :program
  attr_readonly :program_id
  has_many :cohort_slots, dependent: :delete_all, inverse_of: :cohort
  has_many :enrollments, dependent: :restrict_with_error

  validates :name, :starts_on, presence: true
  validate :known_time_zone
  validate :time_zone_kept_while_scheduled, on: :update

  def today(at = Time.current)
    at.in_time_zone(time_zone).to_date
  end

  # Weeks begin on the first weekday of the run of lesson weekdays (Saturday
  # for Sat–Tue lessons), whatever weekday the cohort started on. A weekday
  # with under half the lessons of the busiest one (a make-up day) does not
  # count. With several runs, the one after the longest gap; with no lessons,
  # the start weekday.
  def self.week_start_wday(lesson_dates, starts_on)
    counts = lesson_dates.map(&:wday).tally
    wdays = counts.select { |_, count| count * 2 > counts.values.max.to_i }.keys
    return starts_on.wday if wdays.empty? || wdays.size == 7

    wdays.max_by do |wday|
      gap = wdays.map { |other| (wday - other) % 7 }.reject(&:zero?).min || 7
      [ gap, -((wday - starts_on.wday) % 7) ]
    end
  end

  def self.week_start_on(date, wday)
    date - ((date.wday - wday) % 7)
  end

  def lesson_slots
    slots_of_kind(:lesson)
  end

  def exam_slots
    slots_of_kind(:exam)
  end

  # enrollment_closes_at is an admin override; by default enrollment closes
  # with the first exam window, and a cohort without exams stays open.
  def enrollment_deadline
    enrollment_closes_at || exam_slots.minimum(:closes_at)
  end

  def enrollment_open?(at = Time.current)
    deadline = enrollment_deadline
    deadline.nil? || at < deadline
  end

  # Removing the slots would hide ticked lessons and taken exams from their
  # learners, so it is refused once anyone has made progress.
  def clear_schedule!
    if learner_progress?
      errors.add(:base, :schedule_has_progress)
      return false
    end

    cohort_slots.delete_all
    true
  end

  def learner_progress?
    LessonCompletion.joins(:enrollment).where(enrollments: { cohort_id: id }).exists? ||
      ExamAttempt.joins(:enrollment).where(enrollments: { cohort_id: id }).exists?
  end

  # Exams scheduled here that cannot open because no question is written yet.
  def exams_without_questions
    scheduled = cohort_slots.joins(:program_item).where(program_items: { hidden: false }).select("program_items.exam_id")
    Exam.where(id: scheduled).where.missing(:questions)
  end

  private

  def slots_of_kind(kind)
    cohort_slots.joins(:program_item).merge(ProgramItem.where(kind: kind).order(:position))
  end

  # Lesson dates are read in the cohort's zone while exam windows are stored
  # instants, so a new zone would move one and not the other. Regenerate the
  # schedule instead.
  def time_zone_kept_while_scheduled
    errors.add(:time_zone, :kept_while_scheduled) if will_save_change_to_time_zone? && cohort_slots.exists?
  end

  def known_time_zone
    errors.add(:time_zone, :inclusion) unless ActiveSupport::TimeZone[time_zone.to_s]
  end
end
