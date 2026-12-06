class Lesson < ApplicationRecord
  include MediaHandler
  include Publishable
  include DomainAssignable
  include AudioFallback
  include AttachmentSerializable
  include TranscriptionConcern

  enum :audio_review_status, { pending: 0, flagged: 1, verified: 2, duplicate: 3 }
  enum :audio_sync_status, {
    audio_matches: 0,
    audio_mismatch: 1,
    processing: 2,
    audio_fixed: 3
  }, prefix: :sync

  belongs_to :series
  has_many :program_items, dependent: :restrict_with_error
  delegate :scholar, to: :series

  validates :title, presence: true
  validates :youtube_url, uniqueness: true, allow_blank: true

  has_one_attached :thumbnail, service: Rails.application.config.public_storage
  has_one_attached :audio, service: Rails.application.config.public_storage
  has_one_attached :video, service: Rails.application.config.public_storage
  has_one_attached :final_audio, service: :public_media_aws

  has_rich_text :content

  # Scopes
  scope :recent, -> { order(published_at: :desc) }
  scope :by_series, ->(series_id) { where(series_id: series_id) if series_id.present? }
  scope :with_audio, -> { joins(:audio_attachment) }
  scope :without_audio, -> { where.missing(:audio_attachment) }
  scope :with_final_audio, -> { joins(:final_audio_attachment) }
  scope :with_youtube_url_missing_video, -> { where.not(youtube_url: [ nil, "" ]).where.missing(:video_attachment) }

  scope :ordered_by_lesson_number, -> { order(Arel.sql("COALESCE(position, 999999)")) }
  scope :with_playlist_card_data, -> { includes(series: :scholar).with_attached_audio.with_attached_final_audio.with_attached_video }

  default_scope { ordered_by_lesson_number }

  # Ransack configuration
  def self.ransackable_attributes(auth_object = nil)
    [ "created_at", "description", "duration", "id", "published", "published_at", "series_id", "title", "updated_at" ]
  end

  def self.ransackable_associations(auth_object = nil)
    [ "series" ]
  end

  def media_type
    video? ? I18n.t("common.video") : I18n.t("common.audio")
  end

  def full_title
    "#{series_title} #{title}"
  end

  def audio_file_size
    return nil unless has_any_audio?

    best_audio.blob.byte_size
  end

  def podcast_title
    "#{position} - #{series.title} - #{title}"
  end

  def series_title
    series.title
  end

  def extract_lesson_number
    match = title.match(/(\d+)/)
    match ? match[1].to_i : Float::INFINITY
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
    "https://#{host}#{Rails.application.routes.url_helpers.series_lesson_path(scholar, series, self)}"
  end

  def generate_optimize_audio_bucket_key
    # todo fix position nil case I did update some
    # that had no position with the the id but need to fix properly
    "all-audios/#{scholar.full_name}/series/#{series_title}/#{position}.mp3"
  end

  def generate_final_audio_bucket_key
    raise ArgumentError, "Lesson##{id} must have a position to generate final_audio bucket key" if position.blank?

    "all-audios/#{scholar.full_name}/series/#{series_title}/#{position}.mp3"
  end

  def scholar
    series.scholar
  end

  # LessonsController finds the series on the site before the lesson.
  def served_on?(domain)
    super && Series.published.for_domain_id(domain.id).exists?(series_id)
  end
end
