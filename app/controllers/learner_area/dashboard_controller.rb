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
      @today_progress = @progresses.first if @progresses.first && today_screen?(@progresses.first)
    end

    private

    def dashboard_rank(progress)
      if progress.enrollment.certificate || progress.finished? then 2
      elsif progress.started? then 0
      else 1
      end
    end

    def today_screen?(progress)
      dashboard_rank(progress).zero? && progress.scheduled?
    end
  end
end
