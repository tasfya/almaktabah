# frozen_string_literal: true

class NewsController < ApplicationController
  include TypesenseListable
  before_action :set_news, only: [ :show ]
  before_action :setup_news_breadcrumbs

  def index
    cache_page(duration: 1.day)
    typesense_collection_search("news")
  end

  def show
    cache_page(duration: 1.week)
    description = @news.description.presence || (@news.content.present? ? @news.content.to_plain_text.truncate(MetaTags.config.description_limit) : "")
    image_url = @news.thumbnail.attached? ? url_for(@news.thumbnail) : nil
    set_meta_tags(
      title: @news.title,
      description: description,
      canonical: canonical_url_for(@news),
      og: {
        title: @news.title,
        description: description,
        type: "article",
        url: canonical_url_for(@news),
        image: image_url
      }
    )
  end

  def legacy_redirect
    news = News.friendly
               .includes(scholar: :default_domain)
               .for_domain_id(@domain.id)
               .published
               .find(params[:id])
    redirect_to news_path(news.scholar, news), status: :moved_permanently
  rescue ActiveRecord::RecordNotFound
    render_record_not_found(t("messages.news_not_found"), news_index_path)
  end

  private

  def set_news
    @scholar = Scholar.includes(:default_domain).friendly.find(params[:scholar_id])
    @news = @scholar.news.friendly
                    .includes(scholar: :default_domain)
                    .for_domain_id(@domain.id)
                    .published
                    .find(params[:id])
    if slug_mismatch?(:scholar_id, @scholar) || slug_mismatch?(:id, @news)
      redirect_to news_path(@scholar, @news), status: :moved_permanently
    end
  rescue ActiveRecord::RecordNotFound
    redirect_to_serving_site(@scholar&.news) || render_record_not_found(t("messages.news_not_found"), news_index_path)
  end

  def setup_news_breadcrumbs
    case action_name
    when "index"
      breadcrumb_for(t("breadcrumbs.news"), news_index_path)
    when "show"
      breadcrumb_for(t("breadcrumbs.news"), news_index_path)
      breadcrumb_for(@news.title, news_path(@scholar, @news))
    end
  end
end
