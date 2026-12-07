# frozen_string_literal: true

module TypesenseSearch
  # Published scholars a query names: every query word is in the scholar's
  # name or alias (e.g. "ابن باز"), compared through the search normaliser,
  # and the query is the whole alias or two words or more with one that is
  # not a common name part. A lone "محمد" or "الله" names no one. ابن and بن
  # are one word (Schema::MULTI_WAY_SYNONYMS).
  module ScholarMatch
    COMMON = %w[بن عبد ابو ابي ال الله].freeze
    LIMIT = 3
    CACHE_FOR = 12.hours

    module_function

    def call(query)
      words = ArabicText.match_stems(query)
      return [] if (words - COMMON).empty?

      ids = names.filter_map do |id, aliases, all_words|
        id if (words - all_words).empty? && (words.size >= 2 || aliases.include?(words))
      end
      Scholar.where(id: ids.first(LIMIT)).includes(:site_domain, :default_domain).to_a
    end

    # [id, [alias stems...], stems of every name] per published scholar.
    def names
      Rails.cache.fetch([ "scholar_match_names", 2, Scholar.where(published: true).maximum(:updated_at) ], expires_in: CACHE_FOR) do
        Scholar.where(published: true).order(:id).pluck(:id, :full_name, :full_name_alias).map do |id, full_name, name_alias|
          aliases = [ full_name, name_alias ].compact_blank.map { |name| ArabicText.match_stems(name) }
          [ id, aliases, aliases.flatten.uniq ]
        end
      end
    end
  end
end
