class LessonsController < ApplicationController
  before_action :set_lesson, only: [ :show ]
  before_action :setup_lessons_breadcrumbs, only: [ :show ]

  def show
    cache_page(duration: 1.week)
    listed = @series.listed_lessons(@domain.id)
    page = listed.listed_before(@lesson).count / Series::LESSONS_PER_PAGE + 1
    @lessons_pagy, @series_lessons = pagy(listed, page: page, limit: Series::LESSONS_PER_PAGE, limit_extra: false)
    @previous_lesson = @lesson.previous_in_series(@domain.id)
    @next_lesson = @lesson.next_in_series(@domain.id)

    description = @lesson.description.to_s.truncate(MetaTags.config.description_limit)
    set_meta_tags(
      title: @lesson.title,
      description: description,
      canonical: canonical_url_for(@lesson),
      og: {
        title: @lesson.title,
        description: description,
        type: "article",
        url: canonical_url_for(@lesson)
      }
    )
  end

  def legacy_index_redirect
    redirect_to series_index_path, status: :moved_permanently
  end

  def legacy_redirect
    lesson = Lesson.for_domain_id(@domain.id).published.find(params[:id])
    series = lesson.series
    scholar = series&.scholar
    if series && scholar
      redirect_to series_lesson_path(scholar.slug, series, lesson), status: :moved_permanently
    else
      render_record_not_found(t("messages.lesson_not_found"), series_index_path)
    end
  rescue ActiveRecord::RecordNotFound
    render_record_not_found(t("messages.lesson_not_found"), series_index_path)
  end

  private

  def setup_lessons_breadcrumbs
    breadcrumb_for(t("breadcrumbs.series"), series_index_path)
    breadcrumb_for(@series.title, series_path(@scholar, @series))
    breadcrumb_for(@lesson.title, series_lesson_path(@scholar, @series, @lesson))
  end

  def set_lesson
    @scholar = Scholar.includes(:default_domain).friendly.find(params[:scholar_id])
    @series = @scholar.series.friendly.for_domain_id(@domain.id).published.find(params[:series_id])
    @lesson = @series.lessons.for_domain_id(@domain.id).published.find(params[:id])
    if slug_mismatch?(:scholar_id, @scholar) || slug_mismatch?(:series_id, @series)
      redirect_to series_lesson_path(@scholar, @series, @lesson), status: :moved_permanently
    end
  rescue ActiveRecord::RecordNotFound => e
    return redirect_to_moved_lesson if moved_lesson

    Rails.logger.info "Lesson lookup failed: #{e.message} (scholar_id=#{params[:scholar_id]}, series_id=#{params[:series_id]}, id=#{params[:id]})"
    render_record_not_found(t("messages.lesson_not_found"), series_index_path)
  end

  # A lesson moved to another series (and possibly another scholar) keeps its
  # id, so its old URL points to its new home instead of a 404: on this site
  # if it is still served here, otherwise on its canonical site (a lesson
  # moved to another scholar leaves the old scholar's site). An unpublished
  # copy of another lesson's recording points to that lesson.
  def moved_lesson
    return @moved_lesson if defined?(@moved_lesson)

    lesson = Lesson.find_by(id: params[:id])
    lesson = lesson.duplicate_of if lesson && !lesson.published? && lesson.duplicate_of_id
    lesson = nil unless lesson&.published?
    @moved_lesson = lesson if lesson && (lesson.served_on?(@domain) || moved_lesson_domain(lesson) != @domain)
  end

  def moved_lesson_domain(lesson)
    @moved_lesson_domain ||= lesson.served_on?(@domain) ? @domain : canonical_domain_for(lesson)
  end

  def redirect_to_moved_lesson
    series = moved_lesson.series
    path = series_lesson_path(series.scholar, series, moved_lesson)
    domain = moved_lesson_domain(moved_lesson)
    return redirect_to(path, status: :moved_permanently) if domain == @domain || domain.host.blank?

    redirect_to "#{request.protocol}#{domain.host}#{":#{request.port}" unless request.standard_port?}#{path}",
      status: :moved_permanently, allow_other_host: true
  end
end
