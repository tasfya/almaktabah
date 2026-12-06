# frozen_string_literal: true

class SeriesController < ApplicationController
  include TypesenseListable
  before_action :set_series, only: [ :show ]
  before_action :setup_series_breadcrumbs

  def index
    cache_page(duration: 1.day)
    typesense_collection_search("series")
  end

  def show
    cache_page(duration: 1.week)
    @lessons = @series.lessons.for_domain_id(@domain.id).published.ordered_by_lesson_number.with_playlist_card_data

    description = @series.description.to_s.truncate(MetaTags.config.description_limit)
    set_meta_tags(
      title: @series.seo_show_title,
      description: description,
      canonical: canonical_url_for(@series),
      og: {
        title: @series.seo_show_title,
        description: description,
        type: "article",
        url: canonical_url_for(@series)
      }
    )
  end

  def legacy_redirect
    series = Series.for_domain_id(@domain.id).published.find(params[:id])
    redirect_to series_path(series.scholar.slug, series), status: :moved_permanently
  rescue ActiveRecord::RecordNotFound, NoMethodError
    render_record_not_found(t("messages.series_not_found"), series_index_path)
  end

  private

  def setup_series_breadcrumbs
    case action_name
    when "index"
      breadcrumb_for(t("breadcrumbs.series"), series_index_path)
    when "show"
      breadcrumb_for(t("breadcrumbs.series"), series_index_path)
      breadcrumb_for(@series.title, series_path(@series.scholar, @series))
    end
  end

  def set_series
    @scholar = Scholar.includes(:default_domain).friendly.find(params[:scholar_id])
    @series = @scholar.series.friendly
                      .for_domain_id(@domain.id)
                      .published
                      .find(params[:id])
    if slug_mismatch?(:scholar_id, @scholar) || slug_mismatch?(:id, @series)
      redirect_to series_path(@scholar, @series), status: :moved_permanently
    end
  rescue ActiveRecord::RecordNotFound
    render_record_not_found(t("messages.series_not_found"), series_index_path)
  end
end
