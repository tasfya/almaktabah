# frozen_string_literal: true

module TypesenseListable
  extend ActiveSupport::Concern
  include SearchPage

  private

  def typesense_collection_search(content_type)
    @query = params[:q].is_a?(String) ? params[:q].strip.presence : nil
    topics = Array.wrap(params[:topics]).grep(String).compact_blank
    @search_filters = { scholars: params[:scholars], content_types: [ content_type ], topics: topics }
    @topic_catalog = TopicCatalog.for(@domain, content_type)
    @all_content_types = TypesenseSearch::Collections::NAMES
    @hide_content_type_filter = true
    @hide_section_header = true

    search = lambda do |query, page: params[:page]|
      TypesenseSearch::CollectionSearchService.new(
        collection: content_type,
        query: query,
        domain_id: @domain&.id,
        scholars: params[:scholars],
        topics: topics,
        page: page,
        per_page: params[:per_page]&.to_i.presence || 15
      ).call
    end
    result = search.call(@query)

    @results = result.grouped_hits
    @facets = result.facets
    @total_results = result.total_found
    @page = result.page
    @per_page = result.per_page
    @total_pages = result.total_pages
    load_search_page_extras(result) { |query| search.call(query, page: 1) }

    set_noindex_meta_tags(empty: @total_results == 0)
    # Never keep an empty topic page in the cache: the search may have failed.
    no_store if topics.any? && @total_results.zero?
    render "search/index"
  end
end
