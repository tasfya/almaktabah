# frozen_string_literal: true

# What the search results page shows around the hits: a link to the scholar
# whose name was searched, and for an empty result a "did you mean" and the
# site's popular topics.
module SearchPage
  extend ActiveSupport::Concern

  private

  # Yields a query to run the same search with, for the "did you mean" check.
  def load_search_page_extras(result)
    return if @query.blank?

    @relaxed_results = result.relaxed?
    @matched_scholars = TypesenseSearch::ScholarMatch.call(@query)
    return unless result.empty?

    @popular_topics = PopularTopics.for(@domain)
    converted = TypesenseSearch::KeyboardLayout.to_arabic(@query)
    return if converted.blank?

    # Only an exact match: the relaxed pass finds something for most strings.
    suggestion = yield(converted)
    @did_you_mean = converted unless suggestion.empty? || suggestion.relaxed?
  end
end
