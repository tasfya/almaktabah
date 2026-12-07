# frozen_string_literal: true

# The topics (the `category` column) a site can be browsed by, per content
# type. A topic is browsable when it is set, isn't the "uncategorized"
# placeholder, and has at least MIN_ITEMS published items on the site; one-off
# values (often a title pasted into the field) and the placeholder lead
# nowhere useful. Topic chips, the listing filter and the related block all
# follow this rule.
class TopicCatalog
  UNCATEGORIZED = "غير مصنف"
  MIN_ITEMS = 2
  # The listing filter needs this share of the listed items in browsable
  # topics other than the largest one (see #filter_counts).
  MIN_FILTER_SHARE = 0.2
  MODELS = { "fatwa" => "Fatwa", "lecture" => "Lecture", "series" => "Series" }.freeze

  def self.for(domain, type)
    new(domain&.id, type)
  end

  def initialize(domain_id, type)
    @domain_id = domain_id
    @model = MODELS[type.to_s]&.constantize
  end

  # { topic => published items on the site }, most used first.
  def counts
    return {} unless @model && @domain_id

    @counts ||= Rails.cache.fetch([ "topic_catalog", @domain_id, @model.name ], expires_in: 1.hour) do
      on_site.where.not(category: [ nil, "", UNCATEGORIZED ])
            .group(:category).count
            .select { |_, count| count >= MIN_ITEMS }
            .sort_by { |topic, count| [ -count, topic ] }.to_h
    end
  end

  # The topics offered as a listing filter. Most records carry no topic, or a
  # catch-all one (most of a site's fatwas under «فتاوى متنوعة»), and then a
  # filter would hide nearly everything whatever you pick. So the filter is
  # offered only when a fair share of the listed items sit in topics other
  # than the largest one. Chips and the related block still use #counts.
  def filter_counts
    @filter_counts ||= if counts.size < 2
      {}
    else
      spread = counts.values.sum - counts.values.max
      spread >= MIN_FILTER_SHARE * listed_count ? counts : {}
    end
  end

  def browsable?(topic)
    topic.present? && counts.key?(topic)
  end

  # A few other items in the record's topic: those published just before it,
  # topped up with the newest, so pages in a big topic don't all list the
  # same four.
  def related(record, limit: 4)
    return [] unless browsable?(record.category)

    scope = on_site.includes(:scholar)
                  .where(category: record.category).where.not(id: record.id)
                  .order(published_at: :desc)
    items = record.published_at ? scope.where(published_at: ...record.published_at).limit(limit).to_a : []
    items + (items.size < limit ? scope.where.not(id: items.map(&:id)).limit(limit - items.size).to_a : [])
  end

  private

  def listed_count
    Rails.cache.fetch([ "topic_catalog_listed", @domain_id, @model.name ], expires_in: 1.hour) { on_site.count }
  end

  # Published records listed on the site, each once. A series is listed only
  # once it has a published lesson (Series#listed?).
  def on_site
    scope = @model.published.where(id: DomainAssignment.where(domain_id: @domain_id, assignable_type: @model.name).select(:assignable_id))
    scope = scope.where(id: Lesson.published.select(:series_id)) if @model == Series
    scope
  end
end
