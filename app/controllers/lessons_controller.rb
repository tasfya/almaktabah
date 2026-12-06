class LessonsController < ApplicationController
  before_action :set_lesson, only: [ :show ]
  before_action :setup_lessons_breadcrumbs, only: [ :show ]

  def show
    cache_page(duration: 1.week)
    listed = @series.listed_lessons(@domain.id)
    page = lessons_listed_before(listed) / Series::LESSONS_PER_PAGE + 1
    @lessons_pagy, @series_lessons = pagy(listed, page: page, limit: Series::LESSONS_PER_PAGE, limit_extra: false)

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

  def lessons_listed_before(listed)
    listed.where("COALESCE(lessons.position, 999999) < :position OR (COALESCE(lessons.position, 999999) = :position AND lessons.id < :id)",
                 position: @lesson.position || 999999, id: @lesson.id).count
  end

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
    Rails.logger.info "Lesson lookup failed: #{e.message} (scholar_id=#{params[:scholar_id]}, series_id=#{params[:series_id]}, id=#{params[:id]})"
    render_record_not_found(t("messages.lesson_not_found"), series_index_path)
  end
end
