# frozen_string_literal: true

module TypesenseSearch
  # How a text query is sent to Typesense.
  #
  # On a current schema (see Schema) the query is stemmed like the *_stem
  # fields and runs in two passes across every collection at once: a strict
  # pass that needs every word, untouched; then, only when that finds nothing
  # anywhere, a relaxed pass that tolerates typos on longer words and drops
  # words. Typesense's own fallback works per collection, so one collection's
  # exact hits would sit next to another's loose ones; deciding on the union
  # total keeps exact and normalised matches above typo matches.
  class QueryPlan
    STRICT = {
      "num_typos" => 0,
      "typo_tokens_threshold" => 0,
      "drop_tokens_threshold" => 0
    }.freeze

    RELAXED = {
      "num_typos" => 2,
      "min_len_1typo" => 5,
      "min_len_2typo" => 8,
      "typo_tokens_threshold" => 1,
      "drop_tokens_threshold" => 1
    }.freeze

    attr_reader :query

    def initialize(query, current: Schema.current?, relaxed: false)
      @query = query.to_s.strip
      @current = current
      @relaxed = relaxed
    end

    def current? = @current

    def text? = @query.present?

    # True when a strict pass found nothing and a relaxed one is worth a try.
    def relaxed? = @relaxed

    def relaxable?
      @current && text? && !@relaxed
    end

    def relaxed
      self.class.new(@query, current: @current, relaxed: true)
    end

    def q
      return "*" unless text?
      return @query unless @current

      ArabicText.stem(@query).presence || @query
    end

    # Per-search parameters for one collection.
    def search_params(collection)
      return legacy_search_params(collection) unless @current && text?

      {
        "query_by" => Schema.query_by(collection),
        "query_by_weights" => Schema.query_by_weights(collection),
        "exclude_fields" => Collections.hit_params(collection)["exclude_fields"]
      }.merge(@relaxed ? RELAXED : STRICT)
    end

    def text_sort
      @current ? "_text_match:desc,rank_boost:desc" : "_text_match:desc"
    end

    def highlighter
      Highlighter.new(@query) if text?
    end

    private

    def legacy_search_params(collection)
      { "query_by" => Collections::SEARCHABLE_FIELDS[collection] }.merge(Collections.hit_params(collection))
    end
  end
end
