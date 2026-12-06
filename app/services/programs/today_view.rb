module Programs
  # What the learner's Today screen shows for one enrollment, decided from
  # Progress alone: the lesson for the main card, the backlog, the exam to
  # mention and what comes next.
  class TodayView
    attr_reader :progress

    def initialize(progress)
      @progress = progress
    end

    # Today's lesson while it is unticked, otherwise the oldest unticked one.
    def main_item
      return @main_item if defined?(@main_item)

      due = progress.due_lessons
      @main_item = due.find { |lesson| released_today?(lesson) } || due.first
    end

    def main_reason
      return unless main_item

      released_today?(main_item) ? :today : :catch_up
    end

    def catch_up_items
      progress.due_lessons - [ main_item ]
    end

    def lesson_day?
      progress.lesson_items.any? { |lesson| released_today?(lesson) }
    end

    def next_lesson
      lesson = progress.lesson_items.find { |item| progress.slot_for(item).available_on > progress.today }
      { item: lesson, on: progress.slot_for(lesson).available_on } if lesson
    end

    # The exam to act on (open, or open but waiting on lessons); otherwise the
    # last missed one, until the next exam's window opens.
    def exam_notice
      exam = progress.pending_exams.first || last_missed_exam
      return unless exam

      { item: exam, state: progress.exam_state(exam), lessons_left: progress.lessons_left_before(exam).size }
    end

    # The lessons between the previous exam and this one.
    def exam_covers(exam_item)
      previous = progress.exam_items.select { |exam| exam.position < exam_item.position }.last
      covers = progress.lesson_items.select do |lesson|
        lesson.position < exam_item.position && (previous.nil? || lesson.position > previous.position)
      end
      ActiveRecord::Associations::Preloader.new(records: covers, associations: { matn_item: :book }).call
      covers
    end

    # The exam before this one, when the learner submitted it: right answers
    # out of its questions.
    def previous_exam_result(exam_item)
      previous = progress.exam_items.select { |exam| exam.position < exam_item.position }.last
      return unless previous && progress.exam_state(previous) == :submitted

      attempt = progress.enrollment.exam_attempts.find_by(exam_id: previous.exam_id)
      correct = attempt.attempt_answers.joins(:choice).where(choices: { correct: true }).count
      { item: previous, correct: correct, total: previous.exam.questions.size }
    end

    # Lessons and exams released in the current cohort week.
    def week_items
      start = progress.week_start_on(progress.today)
      week = start..(start + 6)
      progress.items.select { |item| !item.book? && week.cover?(progress.slot_for(item).available_on) }
              .sort_by { |item| [ progress.slot_for(item).available_on, item.position ] }
    end

    private

    def released_today?(item)
      progress.slot_for(item).available_on == progress.today
    end

    def last_missed_exam
      exams = progress.exam_items
      missed = exams.select { |exam| progress.exam_state(exam) == :missed }.last
      return unless missed

      following = exams.find { |exam| exam.position > missed.position }
      missed unless following && progress.slot_for(following).opens_at <= progress.at
    end
  end
end
