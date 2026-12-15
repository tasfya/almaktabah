# frozen_string_literal: true

module TypesenseSearch
  # Search mode for home page: returns mixed results sorted by relevance
  class MixedSearchService
    def initialize(query:, domain_id: nil, content_types: [], scholars: [], page: 1, per_page: Collections::DEFAULT_PER_PAGE)
      @query = query.to_s.strip
      @domain_id = domain_id
      @content_types = normalize_content_types(content_types)
      @scholars = Array(scholars).map(&:to_s).reject(&:blank?)
      @page = [ page.to_i, 1 ].max
      @per_page = per_page.to_i.clamp(1, Collections::MAX_PER_PAGE)
      @filter_builder = FilterBuilder.new(
        domain_id: @domain_id,
        scholars: @scholars
      )
    end

    def call
      return empty_result if selected_collections.empty?

      search(QueryPlan.new(@query))
    rescue ::Typesense::Error, Schema::Stale => e
      Rails.logger.error("Typesense search error: #{e.message}")
      empty_result.tap { |result| result.failed = true }
    end

    private

    def search(plan)
      hits_response = fetch_union_hits(plan)
      if plan.relaxable? && hits_response["found"].to_i.zero?
        plan = plan.relaxed
        hits_response = fetch_union_hits(plan)
      end
      # Union search doesn't support facets, so we need a separate call
      facets_response = Schema.check!(fetch_facets(plan))
      build_result(hits_response, facets_response, plan)
    rescue Schema::Stale
      raise unless plan.current?

      Schema.reset!
      search(QueryPlan.new(@query, current: false))
    end

    def fetch_union_hits(plan)
      response = Client.multi_search.perform(
        { searches: union_searches(plan), union: true },
        {
          "q" => plan.q,
          "sort_by" => plan.text_sort,
          "page" => @page,
          "per_page" => @per_page,
          "highlight_full_fields" => "title,description"
        }
      )
      # A union search can report its error in the body of a 200.
      raise ::Typesense::Error, response["error"] if response["error"]

      response
    rescue ::Typesense::Error => e
      Schema.check!(e)
      raise
    end

    def fetch_facets(plan)
      Client.multi_search.perform(
        { searches: facet_searches(plan) },
        { "q" => plan.q, "per_page" => 0 }
      )
    end

    def union_searches(plan)
      selected_collections.map do |collection|
        {
          "collection" => collection,
          "filter_by" => @filter_builder.build
        }.merge(plan.search_params(collection))
      end
    end

    def facet_searches(plan)
      selected = selected_collections
      searches = Collections::NAMES.map do |collection|
        search = plan.search_params(collection).merge(
          "collection" => collection,
          "facet_by" => Collections::FACET_FIELDS,
          "filter_by" => @filter_builder.build,
          "max_facet_values" => 999
        )
        search["per_page"] = 0 unless selected.include?(collection)
        search
      end

      if @scholars.present?
        selected.each do |collection|
          searches << plan.search_params(collection).merge(
            "collection" => collection,
            "facet_by" => "scholar_name",
            "filter_by" => @filter_builder.without_scholars,
            "per_page" => 0,
            "max_facet_values" => 999
          )
        end
      end

      searches
    end

    def selected_collections
      return Collections::NAMES if @content_types.empty?

      Collections::NAMES.select { |c| @content_types.include?(c.downcase) }
    end

    def build_result(hits_response, facets_response, plan)
      mixed_hits = extract_mixed_hits(hits_response, plan.highlighter)
      selected_indices = selected_collections.map { |c| Collections.index_for(c) }.to_set

      facets = FacetMerger.new(
        facets_response,
        selected_indices: selected_indices,
        scholars_filtered: @scholars.present?,
        content_types_filtered: @content_types.present?,
        selected_scholars: @scholars
      ).merge

      SearchResult.new(
        grouped_hits: { mixed: mixed_hits },
        facets: facets,
        total_found: hits_response["found"] || 0,
        page: @page,
        per_page: @per_page,
        relaxed: plan.relaxed?
      )
    end

    def extract_mixed_hits(response, highlighter)
      hits = (response["hits"] || []).filter_map do |hit|
        content_type = hit.dig("document", "content_type")
        next if content_type.blank?

        SearchHit.new(hit, content_type, highlighter: highlighter)
      end
      SnippetLoader.new(hits, highlighter).call
    end

    def normalize_content_types(content_types)
      Array(content_types).map(&:to_s).map(&:downcase).reject(&:blank?)
    end

    def empty_result
      SearchResult.new(grouped_hits: { mixed: [] }, facets: {}, total_found: 0, page: 1, per_page: @per_page)
    end
  end
end
