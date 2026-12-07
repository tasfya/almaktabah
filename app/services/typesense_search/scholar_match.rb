# frozen_string_literal: true

module TypesenseSearch
  # Published scholars whose name (or its alias, e.g. "ابن باز") contains every
  # word of the query, compared through the search normaliser.
  module ScholarMatch
    # Name particles that alone would match most scholars.
    PARTICLES = %w[ابن بن عبد ابو ابي ال].freeze
    LIMIT = 3

    module_function

    def call(query)
      words = ArabicText.query_stems(query)
      return [] if words.empty? || (words - PARTICLES).empty?

      Scholar.where(published: true).includes(:site_domain).select do |scholar|
        names = [ scholar.full_name, scholar.full_name_alias ].compact_blank
        names.any? { |name| (words - ArabicText.query_stems(name)).empty? }
      end.first(LIMIT)
    end
  end
end
