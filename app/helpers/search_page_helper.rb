# frozen_string_literal: true

module SearchPageHelper
  # "نتائج البحث عن «…»" when a query was searched, the section name otherwise.
  def search_page_heading
    section = t("navigation.#{controller_name}")
    return section if @query.blank?
    return t("search.index.results_heading", query: @query) if controller_name == "home"

    t("search.index.results_heading_in", query: @query, section: section)
  end
end
