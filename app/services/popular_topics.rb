# frozen_string_literal: true

# The categories most used by a site's published fatwas and lectures: the
# topic chips their pages show.
class PopularTopics
  LIMIT = 8
  CACHE_FOR = 12.hours
  MODELS = [ Fatwa, Lecture ].freeze

  def self.for(domain, limit: LIMIT)
    return [] if domain.nil?

    Rails.cache.fetch([ "popular_topics", domain.id, limit ], expires_in: CACHE_FOR) do
      counts = MODELS.map do |model|
        model.where(published: true)
             .where(id: DomainAssignment.where(domain_id: domain.id, assignable_type: model.name).select(:assignable_id))
             .where.not(category: [ nil, "" ])
             .group(:category).count
      end
      counts.reduce({}) { |sum, c| sum.merge(c) { |_, a, b| a + b } }
            .sort_by { |category, count| [ -count, category ] }
            .first(limit).map(&:first)
    end
  end
end
