# frozen_string_literal: true

class FatwasController < ApplicationController
  include TypesenseListable
  before_action :set_fatwa, only: [ :show ]
  before_action :setup_fatwas_breadcrumbs

  def index
    cache_page(duration: 1.day)
    typesense_collection_search("fatwa")
  end

  def show
    cache_page(duration: 1.week)
    description = @fatwa.question.present? ? @fatwa.question.to_plain_text.truncate(MetaTags.config.description_limit) : ""
    set_meta_tags(
      title: @fatwa.title,
      description: description,
      canonical: canonical_url_for(@fatwa),
      og: {
        title: @fatwa.title,
        description: description,
        type: "article",
        url: canonical_url_for(@fatwa)
      }
    )
  end

  def legacy_redirect
    fatwa = Fatwa.includes(:scholar).for_domain_id(@domain.id).published.friendly.find(params[:id])
    redirect_to fatwa_path(fatwa.scholar, fatwa), status: :moved_permanently
  rescue ActiveRecord::RecordNotFound
    render_record_not_found(t("messages.fatwa_not_found"), fatwas_path)
  end

  private

  def set_fatwa
    @scholar = Scholar.includes(:default_domain).friendly.find(params[:scholar_id])
    @fatwa = @scholar.fatwas.friendly
                      .includes(scholar: :default_domain)
                      .for_domain_id(@domain.id)
                      .published
                      .find(params[:id])
    if slug_mismatch?(:scholar_id, @scholar) || slug_mismatch?(:id, @fatwa)
      redirect_to fatwa_path(@scholar, @fatwa), status: :moved_permanently
    end
  rescue ActiveRecord::RecordNotFound
    redirect_to_serving_site(@scholar&.fatwas) || render_record_not_found(t("messages.fatwa_not_found"), fatwas_path)
  end

  def setup_fatwas_breadcrumbs
    case action_name
    when "index"
      breadcrumb_for(t("breadcrumbs.fatwas"), fatwas_path)
    when "show"
      breadcrumb_for(t("breadcrumbs.fatwas"), fatwas_path)
      breadcrumb_for(@fatwa.title, fatwa_path(@scholar, @fatwa))
    end
  end
end
