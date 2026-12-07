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

  # Published records listed on the site, each once. A series is listed only
  # once it has a published lesson (Series#listed?).
  def on_site
    scope = @model.published.where(id: DomainAssignment.where(domain_id: @domain_id, assignable_type: @model.name).select(:assignable_id))
    scope = scope.where(id: Lesson.published.select(:series_id)) if @model == Series
    scope
  end
end
