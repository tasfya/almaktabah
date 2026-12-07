# frozen_string_literal: true

# Published items per scholar and content type on one site, from the same
# Typesense documents the listings read, so the counts match them.
# { scholar_id => { "fatwa" => 12, "series" => 3 } }, or nil when Typesense
# fails, so callers don't cache an outage as "no content".
class ScholarCountsService
  MAX_SCHOLARS = 1000

  def self.for_domain(domain_id, scholar_id: nil)
    return {} if domain_id.blank?

    new(domain_id, scholar_id).fetch
  end

  def initialize(domain_id, scholar_id)
    @domain_id = domain_id
    @scholar_id = scholar_id
  end

  def fetch
    response = Typesense::Client.new(Typesense.configuration).multi_search.perform({ searches: searches }, { "q" => "*" })
    counts = Hash.new { |hash, key| hash[key] = {} }
    response["results"].each_with_index do |result, index|
      raise "Typesense: #{result["error"]}" if result["error"]

      type = TypesenseSearch::Collections::NAMES[index].downcase
      result["facet_counts"].to_a.each do |facet|
        facet["counts"].each { |count| counts[count["value"].to_i][type] = count["count"] }
      end
    end
    counts.default_proc = nil
    counts
  rescue StandardError => e
    Rails.logger.error("ScholarCountsService error (#{e.class}): #{e.message}")
    nil
  end

  private

  def searches
    filter = "domain_ids:=[#{@domain_id}]"
    filter += " && scholar_id:=#{@scholar_id.to_i}" if @scholar_id
    TypesenseSearch::Collections::NAMES.map do |collection|
      { "collection" => collection, "query_by" => "title", "facet_by" => "scholar_id",
        "filter_by" => filter, "max_facet_values" => MAX_SCHOLARS, "per_page" => 0 }
    end
  end
end
