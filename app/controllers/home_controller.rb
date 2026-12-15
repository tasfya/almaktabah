# frozen_string_literal: true

class HomeController < ApplicationController
  include SearchPage

  def index
    cache_page(duration: 1.day)

    @query = params[:q].is_a?(String) ? params[:q].strip.presence : nil
    @search_filters = { scholars: params[:scholars], content_types: params[:content_types] }
    @all_content_types = TypesenseSearch::Collections::NAMES

    result = if @query.present?
      mixed_search(@query, page: params[:page])
    else
      TypesenseSearch::HomeBrowseService.new(
        domain_id: @domain&.id,
        content_types: params[:content_types],
        scholars: params[:scholars],
        per_page: 6
      ).call
    end

    no_store if result.failed?

    @results = result.grouped_hits
    @facets = result.facets
    @total_results = result.total_found
    @page = result.page
    @per_page = result.per_page
    @total_pages = result.total_pages
    load_search_page_extras(result) { |query| mixed_search(query) }

    set_noindex_meta_tags
    render "search/index"
  end

  private

  def mixed_search(query, page: 1)
    TypesenseSearch::MixedSearchService.new(
      query: query,
      domain_id: @domain&.id,
      content_types: params[:content_types],
      scholars: params[:scholars],
      page: page,
      per_page: 21
    ).call
  end
end
