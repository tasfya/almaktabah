module LearnerArea
  # One released lesson on the Today screen's template.
  class LessonsController < BaseController
    def show
      enrollment = current_enrollment
      @item = enrollment.cohort.program.program_items.lesson.find(params[:program_item_id])
      @progress = Programs::Progress.new(enrollment)
      raise ActiveRecord::RecordNotFound unless @progress.available?(@item)

      @cohort = enrollment.cohort
      breadcrumb_for(@cohort.program.title, learner_cohort_path(@cohort))
      set_meta_tags(title: "#{@item.display_title} — #{@cohort.program.title}", noindex: true)
    end
  end
end
