# frozen_string_literal: true

module TypesenseSearch
  class FilterBuilder
    def initialize(domain_id: nil, scholars: [], topics: [])
      @domain_id = domain_id
      @scholars = clean(scholars)
      @topics = clean(topics)
    end

    def build
      filters = []
      filters << domain_filter if @domain_id.present?
      filters << scholars_filter if @scholars.present?
      filters << topics_filter if @topics.present?
      filters.join(" && ")
    end

    # Returns filter without scholar constraint (for disjunctive faceting)
    def without_scholars
      filters = []
      filters << domain_filter if @domain_id.present?
      filters << topics_filter if @topics.present?
      filters.join(" && ")
    end

    private

    def clean(values)
      Array(values).map(&:to_s).reject(&:blank?)
    end

    def domain_filter
      "domain_ids:=[#{@domain_id}]"
    end

    def scholars_filter
      "scholar_name:=[#{escape_list(@scholars)}]"
    end

    # The `category` field arrives with schema v3: a collection built before
    # it rejects this filter, so topic filtering works once the rebuild is live.
    def topics_filter
      "category:=[#{escape_list(@topics)}]"
    end

    def escape_list(values)
      values.map { |n| "`#{sanitize(n)}`" }.join(",")
    end

    def sanitize(value)
      value.delete("`")
    end
  end
end
