class Fatwa < ApplicationRecord
  include Typesense
  include TypesenseAliasDeletes
  include Sluggable
  include Publishable
  include DomainAssignable
  include MediaHandler
  include AudioFallback
  include AttachmentSerializable
  include TranscriptionConcern
  include MediaMonitored

  enum :audio_review_status, { pending: 0, flagged: 1, verified: 2, duplicate: 3 }

  belongs_to :scholar, inverse_of: :fatwas
  has_one_attached :audio, service: Rails.application.config.public_storage
  has_one_attached :video, service: Rails.application.config.public_storage
  has_one_attached :final_audio, service: :public_media_aws
  # The final_audio that played the recording twice, kept after trimming (#866).
  # Never purged, not even with the record.
  has_one_attached :doubled_final_audio, service: :public_media_aws, dependent: false

  has_rich_text :question
  has_rich_text :answer

  typesense enqueue: true, if: [ :published?, :linkable? ] do
    attribute :title
    attribute :content_text do
      question_text = question.present? ? question.to_plain_text : ""
      answer_text = answer.present? ? answer.to_plain_text : ""
      "#{question_text} #{answer_text}".strip
    end

    attribute :content_type do
      "fatwa"
    end
    attribute :slug
    attribute :scholar_name do
      scholar.name
    end
    attribute :scholar_slug do
      scholar.slug
    end
    attribute :scholar_id
    attribute :media_type do
      audio.attached? ? "audio" : "text"
    end
    attribute :audio_url do
      attachment_url(best_audio)
    end
    attribute :domain_ids do
      domain_assignments.pluck(:domain_id)
    end
    attribute :created_at_ts do
      created_at&.to_i
    end
    attribute :url do
      Rails.application.routes.url_helpers.fatwa_path(scholar, self)
    end

    attribute :title_stem do
      TypesenseSearch::ArabicText.stem(title)
    end
    attribute :scholar_stem do
      TypesenseSearch::ArabicText.stem(scholar.name)
    end
    attribute :text_stem do
      TypesenseSearch::ArabicText.stem([ question, answer ].select(&:present?).map(&:to_plain_text).join(" "))
    end
    attribute :transcript_stem do
      TypesenseSearch::ArabicText.stem(transcription_segments.map { |s| s[:text] }.join(" "))
    end
    attribute :category do
      category.presence
    end
    attribute :rank_boost do
      TypesenseSearch::Schema::RANK_BOOST.fetch("Fatwa")
    end

    predefined_fields [
      { "name" => "title", "type" => "string", "locale" => "ar" },
      { "name" => "content_text", "type" => "string", "locale" => "ar" },
      { "name" => "content_type", "type" => "string", "facet" => true },
      { "name" => "slug", "type" => "string" },
      { "name" => "scholar_name", "type" => "string", "facet" => true },
      { "name" => "scholar_slug", "type" => "string" },
      { "name" => "scholar_id", "type" => "int32", "facet" => true },
      { "name" => "media_type", "type" => "string", "facet" => true },
      { "name" => "audio_url", "type" => "string", "optional" => true },
      { "name" => "domain_ids", "type" => "int32[]", "facet" => true },
      { "name" => "created_at_ts", "type" => "int64" },
      { "name" => "url", "type" => "string" }
    ] + TypesenseSearch::Schema.predefined_fields

    metadata TypesenseSearch::Schema::METADATA

    symbols_to_index [ "-", "_" ]
    multi_way_synonyms TypesenseSearch::Schema::MULTI_WAY_SYNONYMS
    token_separators [ "-", "_" ]
  end

  # Ransack configuration
  def self.ransackable_attributes(auth_object = nil)
    [ "category", "description", "created_at", "id", "published", "published_at", "scholar_id", "title", "updated_at" ]
  end

  def self.ransackable_associations(auth_object = nil)
    [ "scholar" ]
  end

  def video?
    video.attached?
  end

  def generate_final_audio_bucket_key
    cat = category.presence || "general"
    filename = title.presence || id.to_s
    "all-audios/#{scholar.full_name}/fatawas/#{cat}/#{filename}.mp3"
  end
end
