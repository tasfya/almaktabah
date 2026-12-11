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
    VERSION = 3
    METADATA = { "schema_version" => VERSION }.freeze
    CHECK_TTL = 60.seconds

    # Searched by the strict and relaxed passes, best field first.
    STEM_FIELDS = %w[title_stem scholar_stem text_stem].freeze
    STEM_WEIGHTS = %w[10 6 3].freeze
    TRANSCRIPT_FIELD = "transcript_stem"
    TRANSCRIPT_WEIGHT = "1"
    TRANSCRIBED_COLLECTIONS = %w[Lecture Fatwa].freeze

    # Indexed only: store false keeps them out of every hit and off disk.
    STEM_FIELD_DEFINITIONS = (STEM_FIELDS + [ TRANSCRIPT_FIELD ]).map do |name|
      { "name" => name, "type" => "string", "optional" => true, "store" => false }
    end.freeze
    RANK_BOOST_FIELD = { "name" => "rank_boost", "type" => "int32", "optional" => true }.freeze
    # The topic shown as a chip on fatwas and lectures; filtered by topic pages.
    CATEGORY_FIELD = { "name" => "category", "type" => "string", "facet" => true, "optional" => true }.freeze

    # Words Typesense treats as one at query time, so they need no reindex:
    # scholars are stored as "بن باز" but searched as "ابن باز" too. Set on
    # every collection the gem or Rebuild creates; `search:synonyms` puts them
    # on the live ones.
    MULTI_WAY_SYNONYMS = [ { "ibn" => %w[ابن بن] } ].freeze
    # Each synonym to one form of its set, for matching done in the app.
    SYNONYM_FORMS = MULTI_WAY_SYNONYMS.flat_map(&:values).flat_map { |words| words.map { |word| [ word, words.last ] } }.to_h.freeze

    # Within a band of similar relevance, series and books come first and
    # news last.
    RANK_BOOST = {
      "Series" => 3, "Book" => 3,
      "Lecture" => 2, "Fatwa" => 2, "Article" => 2,
      "News" => 1
    }.freeze

    module_function

    def predefined_fields
      STEM_FIELD_DEFINITIONS + [ RANK_BOOST_FIELD, CATEGORY_FIELD ]
    end

    def apply_synonyms(client, collection)
      MULTI_WAY_SYNONYMS.each do |synonyms|
        synonyms.each { |id, words| client.collections[collection].synonyms.upsert(id, { "synonyms" => words }) }
      end
    end

    def query_by(collection)
      fields = STEM_FIELDS.dup
      fields << TRANSCRIPT_FIELD if TRANSCRIBED_COLLECTIONS.include?(collection)
      fields.join(",")
    end

    def query_by_weights(collection)
      weights = STEM_WEIGHTS.dup
      weights << TRANSCRIPT_WEIGHT if TRANSCRIBED_COLLECTIONS.include?(collection)
      weights.join(",")
    end

    # Fields a legacy collection may hold from writes made after the deploy;
    # never return them.
    def legacy_exclude_fields
      (STEM_FIELDS + [ TRANSCRIPT_FIELD ]).join(",")
    end

    # Raised when a search hits a collection without the stem fields: after an
    # alias rollback, before this process re-checks.
    class Stale < StandardError; end

    @mutex = Mutex.new
    @checked_at = nil
    @current = false

    # Checked outside the lock so a slow Typesense never queues searches
    # behind it; two threads may check at once, which is harmless.
    def current?
      checked_at, current = @mutex.synchronize { [ @checked_at, @current ] }
      return current if checked_at && Time.current - checked_at <= CHECK_TTL

      current = all_collections_current?
      @mutex.synchronize do
        @current = current
        @checked_at = Time.current
      end
      current
    end

    def reset!
      @mutex.synchronize { @checked_at = nil }
    end

    # Raises Stale when Typesense reports a missing field, in a raised error
    # (union search) or in a per-search result (multi_search).
    def check!(response_or_error)
      messages = if response_or_error.is_a?(Exception)
        [ response_or_error.message ]
      else
        Array(response_or_error["results"]).map { |result| result["error"] }
      end
      raise Stale if messages.any? { |message| message.to_s.match?(/Could not find a (filter )?field/) }

      response_or_error
    end

    def all_collections_current?
      targets = Array(Client.instance.aliases.retrieve["aliases"]).to_h { |a| [ a["name"], a["collection_name"] ] }
      versions = Array(Client.instance.collections.retrieve).to_h { |c| [ c["name"], c.dig("metadata", "schema_version").to_i ] }
      Collections::NAMES.all? { |name| versions.fetch(targets.fetch(name, name), 0) >= VERSION }
    rescue ::Typesense::Error, Faraday::Error, SystemCallError => e
      Rails.logger.warn("Typesense schema check failed: #{e.class}: #{e.message}")
      false
    end
  end
end
