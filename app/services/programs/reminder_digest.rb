module Programs
  # What one enrollment's morning reminder says, evaluated at `at` in the
  # cohort's time zone: on a day that releases a lesson, the one /my puts first
  # (the oldest unheard); exams opening between the start of
  # today and the next reminder, and exams closing before then that the
  # learner has not submitted.
  class ReminderDigest
    attr_reader :enrollment, :at

    def initialize(enrollment, at: Time.current)
      @enrollment = enrollment
      @at = at
    end

    def on
      @on ||= enrollment.cohort.today(at)
    end

    def lesson
      return @lesson if defined?(@lesson)

      view = TodayView.new(progress)
      @lesson = (view.main_item if view.lesson_day?)
    end

    def lesson_from_today?
      lesson.present? && progress.slot_for(lesson).available_on == on
    end

    # An exam that also closes before the next reminder is listed only as closing.
    def exams_opening
      @exams_opening ||= exam_slots.select { |slot| slot.opens_at >= start_of_day && slot.opens_at < next_reminder && slot.closes_at > next_reminder }
    end

    def exams_closing
      @exams_closing ||= exam_slots.select { |slot| slot.closes_at > at && slot.closes_at <= next_reminder }
    end

    def empty?
      lesson.nil? && exams_opening.empty? && exams_closing.empty?
    end

    private

    def progress
      @progress ||= Progress.new(enrollment, at: at)
    end

    def start_of_day
      on.in_time_zone(enrollment.cohort.time_zone)
    end

    def next_reminder
      at + 24.hours
    end

    # Exams the learner can still act on: visible, with questions and a window,
    # not submitted.
    def exam_slots
      @exam_slots ||= progress.exam_items
        .select { |item| item.exam.questions.any? }
        .reject { |item| progress.exam_state(item) == :submitted }
        .filter_map { |item| progress.slot_for(item) }
        .select { |slot| slot.opens_at && slot.closes_at }
        .sort_by(&:opens_at)
    end
  end
end
