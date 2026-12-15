# frozen_string_literal: true

module TypesenseSearch
  SearchResult = Struct.new(:grouped_hits, :facets, :total_found, :page, :per_page, :relaxed, :failed, keyword_init: true) do
    # True when nothing matched every word exactly and the hits come from the
    # typo-tolerant pass.
    def relaxed? = relaxed.present?

    # True when Typesense could not answer, as opposed to finding nothing.
    def failed? = failed.present?

    def total_pages
      return 0 if per_page.zero?

      (total_found.to_f / per_page).ceil
    end

    def empty?
      total_found.zero?
    end

    def has_results_for?(type)
      grouped_hits[type.to_sym]&.any?
    end
  end
end
