# frozen_string_literal: true

module Api
  # Public, read-only search of the requested site, with the website's results.
  # Not an Api::BaseController: the other endpoints need a token.
  class SearchController < ActionController::API
    include AddressRateKey

    TYPES = TypesenseSearch::Collections::NAMES.map(&:downcase).freeze
    MAX_QUERY_LENGTH = 200
    MAX_PAGE = 50
    DEFAULT_PER_PAGE = 10
    MAX_PER_PAGE = 20
    EXCERPT_LENGTH = 300

    class InvalidParameter < StandardError; end

    before_action :no_store
    rate_limit to: 60, within: 1.minute, by: :address_rate_key, with: :refuse_rate_limited
    rescue_from(InvalidParameter) { |error| render_error(error.message, :bad_request) }
    rescue_from Faraday::Error, SystemCallError do |error|
      Rails.logger.error("Typesense unreachable: #{error.class}: #{error.message}")
      render_unavailable
    end

    def index
      domain = Domain.for_request_host(request.host)
      return render_error("Unknown site", :not_found) if domain.nil?

      query = query_param
      result = TypesenseSearch::MixedSearchService.new(
        query: query,
        domain_id: domain.id,
        content_types: [ type_param ].compact,
        scholars: [ text_param(:scholar) ].compact,
        page: number_param(:page, default: 1, max: MAX_PAGE),
        per_page: number_param(:per_page, default: DEFAULT_PER_PAGE, max: MAX_PER_PAGE)
      ).call
      return render_unavailable if result.failed?

      render json: {
        query: query,
        exact: !result.relaxed?,
        total: result.total_found,
        page: result.page,
        per_page: result.per_page,
        total_pages: [ result.total_pages, MAX_PAGE ].min,
        results: result.grouped_hits[:mixed].map { |hit| hit_json(hit) }
      }
    end

    private

    # A query without a letter or digit is refused: "*" lists the whole index.
    def query_param
      query = text_param(:q)
      raise InvalidParameter, "q is required" unless query&.match?(/[\p{L}\p{N}]/)
      raise InvalidParameter, "q is longer than #{MAX_QUERY_LENGTH} characters" if query.length > MAX_QUERY_LENGTH

      query
    end

    def type_param
      type = text_param(:type)&.downcase
      raise InvalidParameter, "type must be one of: #{TYPES.join(', ')}" unless type.nil? || TYPES.include?(type)

      type
    end

    def text_param(name)
      value = params[name]
      raise InvalidParameter, "#{name} must be text" unless value.nil? || value.is_a?(String)

      value&.strip.presence
    end

    def number_param(name, default:, max:)
      value = text_param(name)
      return default if value.nil?

      number = Integer(value, 10, exception: false)
      raise InvalidParameter, "#{name} must be between 1 and #{max}" unless number&.between?(1, max)

      number
    end

    def hit_json(hit)
      {
        type: hit.content_type,
        id: hit.id.to_i,
        title: hit.title,
        scholar: hit.scholar_name,
        url: absolute_url(hit.url),
        excerpt: plain_text(hit.snippet || hit.description).truncate(EXCERPT_LENGTH),
        audio_url: absolute_url(hit.audio_url),
        video_url: absolute_url(hit.video_url)
      }
    end

    def absolute_url(url)
      url&.start_with?("/") ? "#{request.base_url}#{url}" : url
    end

    def plain_text(html)
      CGI.unescapeHTML(ActionController::Base.helpers.strip_tags(html.to_s))
    end

    def refuse_rate_limited
      render_error("Too many requests, try again in a minute", :too_many_requests)
    end

    def render_unavailable
      render_error("Search is unavailable, try again later", :service_unavailable)
    end

    def render_error(message, status)
      render json: { error: message }, status: status
    end
  end
end
