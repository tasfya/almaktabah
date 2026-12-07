# frozen_string_literal: true

class ScholarsController < ApplicationController
  def index
    return render_page_not_found unless @domain.hub?

    @counts = ScholarCountsService.for_domain(@domain.id)
    @counts ? cache_page(duration: 1.day) : no_store
    @counts ||= {}
    @scholars = Scholar.published.includes(:site_domain, :default_domain).where(id: @counts.keys).sort_by(&:name)
    breadcrumb_for(t("breadcrumbs.scholars"), scholars_path)
    set_meta_tags(title: t("scholars.index.title"), description: t("scholars.index.description"), canonical: canonical_url_for)
  end

  def show
    @scholar = Scholar.published.friendly.find(params[:scholar_id])
    return redirect_to(scholar_path(@scholar), status: :moved_permanently) if slug_mismatch?(:scholar_id, @scholar)

    @counts = ScholarCountsService.for_domain(@domain.id, scholar_id: @scholar.id)&.fetch(@scholar.id, nil) || {}
    return render_page_not_found if @counts.empty?

    cache_page(duration: 1.day)
    @site_domain = @scholar.own_site_domain
    @site_domain = nil if @site_domain == @domain
    breadcrumb_for(t("breadcrumbs.scholars"), scholars_path) if @domain.hub?
    breadcrumb_for(@scholar.name, scholar_path(@scholar))
    description = @scholar.bio.to_plain_text.presence&.truncate(MetaTags.config.description_limit) || t("scholars.show.description", name: @scholar.name)
    set_meta_tags(title: @scholar.name, description: description, canonical: canonical_url_for, og: { title: @scholar.name, description: description })
  rescue ActiveRecord::RecordNotFound
    render_page_not_found
  end
end
