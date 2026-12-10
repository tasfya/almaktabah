class Lecture < ApplicationRecord
  include Typesense
  include TypesenseAliasDeletes
  include Sluggable
  include MediaHandler
  include DomainAssignable
  include Publishable
  include AudioFallback
  include AttachmentSerializable
  include TranscriptionConcern
  include MediaMonitored

  enum :kind, { sermon: 1, conference: 2, benefit: 3 }
  enum :audio_review_status, { pending: 0, flagged: 1, verified: 2, duplicate: 3 }
  enum :audio_sync_status, {
    audio_matches: 0,
    audio_mismatch: 1,
    processing: 2,
    audio_fixed: 3
  }, prefix: :sync

  validates :title, presence: true
  validates :source_url, uniqueness: true, allow_blank: true

  typesense enqueue: true, if: [ :published?, :linkable? ] do
    attribute :title
    attribute :description do
      description || ""
    end
    attribute :content_text do
      [ description, content.to_plain_text ].compact_blank.join("\n\n")
    end

    attribute :content_type do
      "lecture"
    end
    attribute :slug
    attribute :kind
    attribute :duration do
      duration || 0
    end
    attribute :scholar_name do
      scholar.name
    end
    attribute :scholar_slug do
      scholar.slug
    end
    attribute :scholar_id
    attribute :media_type do
      if video.attached? then "video"
      elsif has_any_audio? then "audio"
      else "text"
      end
    end
    attribute :audio_url do
      attachment_url(best_audio)
    end
    attribute :video_url do
      attachment_url(video)
    end
    attribute :thumbnail_url do
      attachment_url(thumbnail)
    end
    attribute :domain_ids do
      domain_assignments.pluck(:domain_id)
    end
    attribute :created_at_ts do
      created_at&.to_i
    end
    attribute :url do
      Rails.application.routes.url_helpers.lecture_path(scholar, self, kind: kind_for_url)
    end

    attribute :title_stem do
      TypesenseSearch::ArabicText.stem(title)
    end
    attribute :scholar_stem do
      TypesenseSearch::ArabicText.stem(scholar.name)
    end
    attribute :text_stem do
      TypesenseSearch::ArabicText.stem([ description, content.to_plain_text ].compact_blank.join(" "))
    end
    attribute :transcript_stem do
      TypesenseSearch::ArabicText.stem(transcription_segments.map { |s| s[:text] }.join(" "))
    end
    attribute :category do
      category.presence
    end
    attribute :rank_boost do
      TypesenseSearch::Schema::RANK_BOOST.fetch("Lecture")
    end

    predefined_fields [
      { "name" => "title", "type" => "string", "locale" => "ar" },
      { "name" => "description", "type" => "string", "locale" => "ar" },
      { "name" => "content_text", "type" => "string", "locale" => "ar" },
      { "name" => "content_type", "type" => "string", "facet" => true },
      { "name" => "slug", "type" => "string" },
      { "name" => "kind", "type" => "string", "facet" => true },
      { "name" => "duration", "type" => "int32" },
      { "name" => "scholar_name", "type" => "string", "facet" => true },
      { "name" => "scholar_slug", "type" => "string" },
      { "name" => "scholar_id", "type" => "int32", "facet" => true },
      { "name" => "media_type", "type" => "string", "facet" => true },
      { "name" => "audio_url", "type" => "string", "optional" => true },
      { "name" => "video_url", "type" => "string", "optional" => true },
      { "name" => "thumbnail_url", "type" => "string", "optional" => true },
      { "name" => "domain_ids", "type" => "int32[]", "facet" => true },
      { "name" => "created_at_ts", "type" => "int64" },
      { "name" => "url", "type" => "string" }
    ] + TypesenseSearch::Schema.predefined_fields

    metadata TypesenseSearch::Schema::METADATA

    symbols_to_index [ "-", "_" ]
    multi_way_synonyms TypesenseSearch::Schema::MULTI_WAY_SYNONYMS
    token_separators [ "-", "_" ]
  end

  has_one_attached :thumbnail, service: Rails.application.config.public_storage
  has_one_attached :audio, service: Rails.application.config.public_storage
  has_one_attached :video, service: Rails.application.config.public_storage
  has_one_attached :final_audio, service: :public_media_aws
  # The final_audio that played the recording twice, kept after trimming (#866).
  # Never purged, not even with the record.
  has_one_attached :doubled_final_audio, service: :public_media_aws, dependent: false
  has_one_attached :pdf, service: Rails.application.config.public_storage

  has_rich_text :content
  belongs_to :scholar, inverse_of: :lectures

  scope :recent, -> { order(published_at: :desc) }
  scope :by_category, ->(category) { where(category: category) if category.present? }
  scope :with_audio, -> { joins(:audio_attachment) }
  scope :without_audio, -> { where.missing(:audio_attachment) }
  scope :with_final_audio, -> { joins(:final_audio_attachment) }
  scope :with_youtube_url_missing_video, -> { where.not(youtube_url: [ nil, "" ]).where.missing(:video_attachment) }


  def self.ransackable_attributes(auth_object = nil)
    [ "category", "created_at", "description", "duration", "id", "published", "published_at", "scholar_id", "title", "updated_at" ]
  end

  def self.ransackable_associations(auth_object = nil)
    [ "scholar" ]
  end

  def podcast_title
    title
  end

  def audio_file_size
    return nil unless has_any_audio?

    best_audio.blob.byte_size
  end

  def summary
    description
  end

  # Returns absolute HTTPS URL for podcast feed (only final_audio on public R2)
  def podcast_audio_url
    return nil unless has_final_audio?
    attachment_url(final_audio)
  end

  # Returns absolute URL to episode page for podcast feed
  def podcast_episode_url(host)
    "https://#{host}#{Rails.application.routes.url_helpers.lecture_path(scholar, self, kind: kind_for_url)}"
  end

  def generate_final_audio_bucket_key
    kind_folder = kind.presence || "general"
    filename = title.presence || id.to_s
    "all-audios/#{scholar.name}/lectures/#{kind_folder}/#{filename}.mp3"
  end

  def kind_for_url
    I18n.t("activerecord.attributes.lecture.kind.#{kind}")
  end

  def seo_show_title
    "#{kind_for_url} - #{title} - #{scholar.full_name}"
  end
end
