class Series < ApplicationRecord
    include Typesense
    include TypesenseAliasDeletes
    include Sluggable
    include Publishable
    include DomainAssignable
    include AttachmentSerializable

    LESSONS_PER_PAGE = 50

    has_one_attached :explainable, service: Rails.application.config.public_storage
    has_many :lessons, dependent: :destroy
    belongs_to :scholar, inverse_of: :series

    typesense enqueue: true, if: [ :listed?, :linkable? ] do
        attribute :title
        attribute :description do
            description || ""
        end
        attribute :content_text do
            description.present? ? description : ""
        end

        attribute :content_type do
            "series"
        end
        attribute :slug
        attribute :lesson_count do
            lessons.count
        end
        attribute :scholar_name do
            scholar.name
        end
        attribute :scholar_slug do
            scholar.slug
        end
        attribute :scholar_id
        attribute :media_type do
            "text"
        end
        attribute :domain_ids do
            domain_assignments.pluck(:domain_id)
        end
        attribute :created_at_ts do
            created_at&.to_i
        end
        attribute :url do
            Rails.application.routes.url_helpers.series_path(scholar, self)
        end

        attribute :title_stem do
          TypesenseSearch::ArabicText.stem(title)
        end
        attribute :scholar_stem do
          TypesenseSearch::ArabicText.stem(scholar.name)
        end
        attribute :text_stem do
          TypesenseSearch::ArabicText.stem(description)
        end
        attribute :category do
          category.presence
        end
        attribute :rank_boost do
          TypesenseSearch::Schema::RANK_BOOST.fetch("Series")
        end

        predefined_fields [
            { "name" => "title", "type" => "string", "locale" => "ar" },
            { "name" => "description", "type" => "string", "locale" => "ar" },
            { "name" => "content_text", "type" => "string", "locale" => "ar" },
            { "name" => "content_type", "type" => "string", "facet" => true },
            { "name" => "slug", "type" => "string" },
            { "name" => "lesson_count", "type" => "int32" },
            { "name" => "scholar_name", "type" => "string", "facet" => true },
            { "name" => "scholar_slug", "type" => "string" },
            { "name" => "scholar_id", "type" => "int32", "facet" => true },
            { "name" => "media_type", "type" => "string", "facet" => true },
            { "name" => "domain_ids", "type" => "int32[]", "facet" => true },
            { "name" => "created_at_ts", "type" => "int64" },
            { "name" => "url", "type" => "string" }
        ] + TypesenseSearch::Schema.predefined_fields

        metadata TypesenseSearch::Schema::METADATA

        symbols_to_index [ "-", "_" ]
        multi_way_synonyms TypesenseSearch::Schema::MULTI_WAY_SYNONYMS
        token_separators [ "-", "_" ]
    end

    # Scopes
    scope :recent, -> { order(published_at: :desc) }
    scope :by_category, ->(category) { where(category: category) if category.present? }
    scope :with_lessons, -> { joins(:lessons).distinct }

    # Ransack configuration
    def self.ransackable_attributes(auth_object = nil)
        [ "category", "created_at", "description", "id", "published", "published_at", "scholar_id", "title", "updated_at" ]
    end

    def self.ransackable_associations(auth_object = nil)
      [ "lessons", "scholar" ]
    end

    def assign_to(domain)
      super(domain)

      # Propagate the domain assignment to all lessons in this series
      lessons.find_each do |lesson|
        lesson.assign_to(domain)
      end
    end

    def seo_show_title
      "#{title} - #{scholar.full_name}"
    end

    # A series with no published lesson opens to nothing: keep it out of
    # search and listings until its first lesson is published.
    def listed?
      published? && lessons.published.exists?
    end

    # The lessons a site lists for this series, in the series order
    # (Lesson.in_series_order). Previous/next lesson are the neighbours here.
    def listed_lessons(domain_id)
      lessons.for_domain_id(domain_id).published.with_playlist_card_data.in_series_order
    end
end
