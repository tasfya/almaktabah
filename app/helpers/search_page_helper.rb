# frozen_string_literal: true

module SearchPageHelper
  # "نتائج البحث عن «…»" when a query was searched, the section name otherwise.
  def search_page_heading
    section = t("navigation.#{controller_name}")
    return section if @query.blank?
    return t("search.index.results_heading", query: @query) if controller_name == "home"

    t("search.index.results_heading_in", query: @query, section: section)
  end

  # The scholar's own site when they have one; their page on the hub comes
  # with the scholar landing pages.
  def scholar_match_url(scholar)
    domain = scholar.site_domain
    return if domain.nil? || domain.host.blank?

    domain == @domain ? root_path : "https://#{domain.host}/"
  end
end
