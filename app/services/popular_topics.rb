# frozen_string_literal: true

# A site's most used topics across fatwas and lectures, each with the listing
# that holds most of it: [[topic, type], ...]. TopicCatalog decides what
# counts as a topic.
class PopularTopics
  LIMIT = 8
  TYPES = %w[fatwa lecture].freeze

  def self.for(domain, limit: LIMIT)
    return [] if domain.nil?

    TYPES.flat_map { |type| TopicCatalog.for(domain, type).counts.map { |topic, count| [ topic, type, count ] } }
         .group_by(&:first).values
         .map { |rows| rows.max_by { |_, type, count| [ count, type ] } }
         .sort_by { |topic, _, count| [ -count, topic ] }
         .first(limit).map { |topic, type, _| [ topic, type ] }
  end
end
