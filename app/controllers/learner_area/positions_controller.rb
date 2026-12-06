module LearnerArea
  # Saves where the learner stopped in a lesson's audio (the learner player
  # sends it while playing and on pause).
  class PositionsController < BaseController
    def update
      enrollment = current_enrollment
      item = enrollment.cohort.program.program_items.lesson.find(params[:program_item_id])
      raise ActiveRecord::RecordNotFound unless Programs::Progress.new(enrollment).available?(item)

      seconds = whole_seconds
      return head :unprocessable_content unless seconds

      save(enrollment, item, seconds)
      head :no_content
    end

    private

    def whole_seconds
      value = params[:seconds]
      seconds = Integer(value, 10, exception: false) if value.is_a?(String) && value.match?(/\A\d+\z/)
      seconds if seconds&.between?(0, LessonPosition::MAX_SECONDS)
    end

    # A pause and the periodic save can race on the first save of a lesson.
    def save(enrollment, item, seconds)
      position = enrollment.lesson_positions.find_or_initialize_by(program_item: item)
      position.update!(seconds: seconds)
    rescue ActiveRecord::RecordNotUnique
      retry
    end
  end
end
