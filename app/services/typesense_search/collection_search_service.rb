# frozen_string_literal: true

module TypesenseSearch
  # Search within a single collection (for collection listing pages)
  class CollectionSearchService
    # topics: category values (the topic chip); a record matches any of them.
    def initialize(collection:, query: nil, domain_id: nil, scholars: [], topics: [], page: 1, per_page: Collections::DEFAULT_PER_PAGE)
      @collection = normalize_collection(collection)
      @query = query.to_s.strip.presence
      @domain_id = domain_id
      @scholars = Array(scholars).map(&:to_s).reject(&:blank?)
      @page = [ page.to_i, 1 ].max
      @per_page = per_page.to_i.clamp(1, Collections::MAX_PER_PAGE)
      @filter_builder = FilterBuilder.new(
        domain_id: @domain_id,
        scholars: @scholars,
        topics: topics
      )
    end

    def call
      search(QueryPlan.new(@query))
    rescue ::Typesense::Error, Schema::Stale => e
      Rails.logger.error("Typesense collection search error: #{e.message}")
      empty_result
    end

    private

    def search(plan)
      response = perform_search(plan)
      if plan.relaxable? && main_found(response).zero?
        plan = plan.relaxed
        response = perform_search(plan)
      end
      build_result(response, plan)
    rescue Schema::Stale
      raise unless plan.current?

      Schema.reset!
      search(QueryPlan.new(@query, current: false))
    end

    def perform_search(plan)
      Schema.check!(Client.multi_search.perform(
        { searches: build_searches(plan) },
        common_params(plan)
      ))
    end

    def main_found(response)
      response.dig("results", 0, "found").to_i
    end

    def build_searches(plan)
      searches = [ main_search(plan) ]

      # Disjunctive faceting: when filtering by scholars, we need a separate query
      # WITHOUT the scholar filter to get accurate scholar facet counts. This lets
      # users see counts for other scholars they could add to their selection.
      if @scholars.present?
        searches << plan.search_params(@collection).merge(
          "collection" => @collection,
          "facet_by" => "scholar_name",
          "filter_by" => @filter_builder.without_scholars,
          "per_page" => 0,
          "max_facet_values" => 999
        )
      end

      searches
    end

    def main_search(plan)
      plan.search_params(@collection).merge(
        "collection" => @collection,
        "facet_by" => Collections::FACET_FIELDS,
        "filter_by" => @filter_builder.build,
        "max_facet_values" => 999
      )
    end

    def common_params(plan)
      {
        "q" => plan.q,
        "sort_by" => @query.present? ? plan.text_sort : "created_at_ts:desc",
        "page" => @page,
        "per_page" => @per_page,
        "highlight_full_fields" => "title,description"
      }
    end

    def build_result(response, plan)
      results = response["results"] || []
      main_result = results[0] || {}
      highlighter = plan.highlighter
      hits = main_result["hits"]&.map { |h| SearchHit.new(h, @collection.downcase, highlighter: highlighter) } || []
      hits = SnippetLoader.new(hits, highlighter).call

      facets = if @scholars.present?
        # Main result facets (excluding scholar_name since it's filtered)
        main_facets = extract_facets(main_result).except("scholar_name")
        # Scholar facets from extra query (without scholar filter for disjunctive counts)
        scholar_facets = extract_facets(results[1] || {})
        main_facets.merge(scholar_facets)
      else
        extract_facets(main_result)
      end

      key = Collections.key_for(@collection)
      SearchResult.new(
        grouped_hits: { key => hits },
        facets: facets,
        total_found: main_result["found"] || 0,
        page: @page,
        per_page: @per_page,
        relaxed: plan.relaxed?
      )
    end

    def extract_facets(result)
      (result["facet_counts"] || []).to_h do |facet|
        counts = Array(facet["counts"]).map { |c| { value: c["value"], count: c["count"] } }
                                       .sort_by { |f| -f[:count] }
        [ facet["field_name"], counts ]
      end
    end

    def empty_result
      key = Collections.key_for(@collection)
      SearchResult.new(grouped_hits: { key => [] }, facets: {}, total_found: 0, page: 1, per_page: @per_page)
    end

    def normalize_collection(collection)
      name = collection.to_s.capitalize
      Collections::NAMES.include?(name) ? name : raise(ArgumentError, "Unknown collection: #{name}")
    end
  end
end
