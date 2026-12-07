# frozen_string_literal: true

# The categories most used by a site's published fatwas and lectures: the
# topic chips their pages show. Spelling variants of one category (spacing,
# hamza, tashkeel) count together under their most used spelling. A topic
# needs at least MIN_ITEMS items; «غير مصنف» is not a topic.
class PopularTopics
  LIMIT = 8
  CACHE_FOR = 12.hours
  MODELS = [ Fatwa, Lecture ].freeze
  UNCATEGORIZED = "غير مصنف"
  MIN_ITEMS = 2

  def self.for(domain, limit: LIMIT)
    return [] if domain.nil?

    Rails.cache.fetch([ "popular_topics", domain.id, limit ], expires_in: CACHE_FOR) do
      raw = Hash.new(0)
      MODELS.each do |model|
        model.where(published: true)
             .where(id: DomainAssignment.where(domain_id: domain.id, assignable_type: model.name).select(:assignable_id))
             .where.not(category: [ nil, "" ])
             .group(:category).count
             .each { |category, count| raw[category.squish] += count }
      end
      raw.delete("")
      raw.delete(UNCATEGORIZED)
      raw.group_by { |category, _| TypesenseSearch::ArabicText.normalize(category) }.values
         .map { |variants| [ variants.max_by { |c, n| [ n, c ] }.first, variants.sum(&:last) ] }
         .select { |_, count| count >= MIN_ITEMS }
         .sort_by { |category, count| [ -count, category ] }
         .first(limit).map(&:first)
    end
  end
end
