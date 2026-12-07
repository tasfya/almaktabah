# frozen_string_literal: true

# A scholar site is a Domain that a scholar names as site_domain or
# default_domain. Content reaches a site only through DomainAssignment rows,
# so a site lists exactly its scholars' records when those rows match them.
# Records used by a program on the site (its matn books and lessons) stay
# whoever wrote them.
class ScholarSite
  OWNED = {
    "Lecture" => :scholar_id,
    "Fatwa" => :scholar_id,
    "Series" => :scholar_id,
    "Book" => :author_id,
    "News" => :scholar_id,
    "Article" => :author_id
  }.freeze
  TYPES = (OWNED.keys + [ "Lesson" ]).freeze

  attr_reader :domain

  def self.all
    linked = Scholar.where.not(site_domain_id: nil).select(:site_domain_id)
    defaults = Scholar.where.not(default_domain_id: nil).select(:default_domain_id)
    Domain.where(id: linked).or(Domain.where(id: defaults))
          .where(%(domains.name IS NOT ?), Domain::ILM_NAME).where(is_default: [ false, nil ])
          .order(:id).map { |domain| new(domain) }
  end

  def initialize(domain)
    @domain = domain
  end

  def scholar_ids
    @scholar_ids ||= Scholar.where(site_domain_id: domain.id).or(Scholar.where(default_domain_id: domain.id)).ids.sort
  end

  # { type => { add: [ids], remove: [ids] } }. "remove" also drops rows whose
  # record no longer exists.
  def plan
    kept = program_record_ids
    TYPES.index_with do |type|
      expected = expected_ids(type)
      assigned = assigned_ids(type)
      { add: (expected - assigned).sort, remove: (assigned - expected - kept.fetch(type, [])).sort }
    end
  end

  def apply!(changes)
    now = Time.current
    changes.each do |type, change|
      change[:remove].each_slice(500) do |ids|
        domain.domain_assignments.where(assignable_type: type, assignable_id: ids).delete_all
      end
      change[:add].each_slice(500) do |ids|
        DomainAssignment.insert_all(ids.map { |id| { domain_id: domain.id, assignable_type: type, assignable_id: id, created_at: now, updated_at: now } })
      end
    end
  end

  # domain_ids is part of every indexed document, and DomainAssignment has no
  # callbacks: upsert what changed once the rows are committed.
  def reindex(changes)
    changes.each do |type, change|
      model = type.constantize
      next unless model.respond_to?(:typesense_index_objects)

      model.published.where(id: change[:add] + change[:remove]).find_in_batches(batch_size: 500) do |batch|
        indexable = batch.select { |record| model.send(:typesense_indexable?, record, model.typesense_options) }
        model.typesense_index_objects(indexable) if indexable.any?
      end
    end
  end

  # Read-only. Published records listed on the site, per type, from the DB.
  def published_counts
    TYPES.index_with do |type|
      type.constantize.published.for_domain_id(domain.id).count
    end
  end

  # Read-only. Problems a visitor would see: other scholars' records, or none.
  def problems(indexed_scholar_counts: nil)
    found = []
    changes = plan
    foreign = changes.sum { |type, change| type.constantize.where(id: change[:remove]).count }
    missing = changes.sum { |type, change| type.constantize.published.where(id: change[:add]).count }
    found << "#{foreign} records by other scholars are assigned" if foreign.positive?
    found << "#{missing} published records of its scholars are not assigned" if missing.positive?
    found << "no published records" if published_counts.except("Lesson").values.sum.zero?
    if indexed_scholar_counts
      others = indexed_scholar_counts.keys - scholar_ids - program_book_author_ids
      found << "search lists scholars #{others.sort.join(", ")}" if others.any?
      found << "search lists nothing" if indexed_scholar_counts.values.sum.zero?
    end
    found
  end

  # Read-only. { scholar_id => documents } the site's search lists, and
  # { content_type => documents } for its menu.
  def indexed_counts
    client = Typesense::Client.new(Typesense.configuration)
    searches = TypesenseSearch::Collections::NAMES.map do |collection|
      { "collection" => collection, "query_by" => "title", "facet_by" => "scholar_id,content_type",
        "filter_by" => "domain_ids:=[#{domain.id}]", "max_facet_values" => 500, "per_page" => 0 }
    end
    response = client.multi_search.perform({ searches: searches }, { "q" => "*" })
    totals = { "scholar_id" => Hash.new(0), "content_type" => Hash.new(0) }
    response["results"].each do |result|
      raise "Typesense: #{result["error"]}" if result["error"]

      result["facet_counts"].to_a.each do |facet|
        facet["counts"].each { |count| totals[facet["field_name"]][count["value"]] += count["count"] }
      end
    end
    { scholars: totals["scholar_id"].transform_keys(&:to_i), content_types: totals["content_type"] }
  end

  private

  def expected_ids(type)
    relation =
      if type == "Lesson"
        Lesson.joins(:series).where(series: { scholar_id: scholar_ids })
      else
        type.constantize.where(OWNED.fetch(type) => scholar_ids)
      end
    relation.distinct.pluck(:id)
  end

  def assigned_ids(type)
    domain.domain_assignments.where(assignable_type: type).distinct.pluck(:assignable_id)
  end

  def program_items
    ProgramItem.where(program_id: domain.domain_assignments.where(assignable_type: "Program").select(:assignable_id))
  end

  # A program lesson's page needs its series on the site too.
  def program_record_ids
    lesson_ids = program_items.where.not(lesson_id: nil).distinct.pluck(:lesson_id)
    {
      "Book" => program_items.where.not(book_id: nil).distinct.pluck(:book_id),
      "Lesson" => lesson_ids,
      "Series" => Lesson.where(id: lesson_ids).distinct.pluck(:series_id)
    }
  end

  def program_book_author_ids
    Book.where(id: program_items.select(:book_id)).distinct.pluck(:author_id)
  end
end
