# frozen_string_literal: true

module TypesenseSearch
  # Versioning of the search schema.
  #
  # A collection built from the current model definitions carries
  # `metadata.schema_version`. Deployed code only queries the *_stem fields once
  # every aliased collection has them, so a deploy that lands before the
  # production rebuild (or an alias rolled back to an older collection) keeps
  # serving the legacy query instead of failing on a missing field.
  module Schema
    VERSION = 2
    METADATA = { "schema_version" => VERSION }.freeze
    CHECK_TTL = 60.seconds

    # Searched by the strict and relaxed passes, best field first.
    STEM_FIELDS = %w[title_stem scholar_stem text_stem].freeze
    STEM_WEIGHTS = %w[10 6 3].freeze
    TRANSCRIPT_FIELD = "transcript_stem"
    TRANSCRIPT_WEIGHT = "1"

    # Indexed only: store false keeps them out of every hit and off disk.
    STEM_FIELD_DEFINITIONS = (STEM_FIELDS + [ TRANSCRIPT_FIELD ]).map do |name|
      { "name" => name, "type" => "string", "optional" => true, "store" => false }
    end.freeze
    RANK_BOOST_FIELD = { "name" => "rank_boost", "type" => "int32", "optional" => true }.freeze

    # Within a band of similar relevance, series and books come first and
    # news last.
    RANK_BOOST = {
      "Series" => 3, "Book" => 3,
      "Lecture" => 2, "Fatwa" => 2, "Article" => 2,
      "News" => 1
    }.freeze

    module_function

    def predefined_fields
      STEM_FIELD_DEFINITIONS + [ RANK_BOOST_FIELD ]
    end

    def query_by(collection)
      fields = STEM_FIELDS.dup
      fields << TRANSCRIPT_FIELD if collection == "Lecture"
      fields.join(",")
    end

    def query_by_weights(collection)
      weights = STEM_WEIGHTS.dup
      weights << TRANSCRIPT_WEIGHT if collection == "Lecture"
      weights.join(",")
    end

    # Fields a legacy collection may hold from writes made after the deploy;
    # never return them.
    def legacy_exclude_fields
      (STEM_FIELDS + [ TRANSCRIPT_FIELD ]).join(",")
    end

    @mutex = Mutex.new
    @checked_at = nil
    @current = false

    def current?
      @mutex.synchronize do
        if @checked_at.nil? || Time.current - @checked_at > CHECK_TTL
          @current = all_collections_current?
          @checked_at = Time.current
        end
        @current
      end
    end

    def reset!
      @mutex.synchronize { @checked_at = nil }
    end

    def all_collections_current?
      Collections::NAMES.all? { |name| collection_version(name) >= VERSION }
    rescue ::Typesense::Error, Faraday::Error, SystemCallError => e
      Rails.logger.warn("Typesense schema check failed: #{e.class}: #{e.message}")
      false
    end

    def collection_version(name)
      Client.instance.collections[name].retrieve.dig("metadata", "schema_version").to_i
    end
  end
end
