module LearnerArea
  class DashboardController < BaseController
    def show
      set_meta_tags(title: t("programs.dashboard.title"), noindex: true)
      enrollments = domain_enrollments.includes(cohort: :program).order(enrolled_at: :desc).to_a
      # Also catches completions that became due without a tick or a submit.
      enrollments.each { |enrollment| Programs::CertificateIssuer.new(enrollment).call }
      ActiveRecord::Associations::Preloader.new(records: enrollments, associations: :certificate).call
      # Cohorts being followed first, then those not started yet, then finished ones.
      @progresses = enrollments.map { |enrollment| Programs::Progress.new(enrollment) }
                               .sort_by.with_index { |progress, index| [ dashboard_rank(progress), index ] }
      @today_progresses = @progresses.select { |progress| today_screen?(progress) }
                                     .sort_by.with_index { |progress, index| [ *today_rank(progress), index ] }
    end

    private

    def dashboard_rank(progress)
      if progress.enrollment.certificate || progress.finished? then 2
      elsif progress.started? then 0
      else 1
      end
    end

    # The longest-waiting lesson first, then exams by closing time, then
    # cohorts with nothing to do now.
    def today_rank(progress)
      if (lesson = progress.due_lessons.first)
        [ 0, progress.slot_for(lesson).available_on.to_time.to_i ]
      elsif (exam = progress.open_exams.first)
        [ 1, progress.slot_for(exam).closes_at.to_i ]
      else
        [ 2, 0 ]
      end
    end

    def today_screen?(progress)
      dashboard_rank(progress).zero? && progress.scheduled?
    end
  end
end
