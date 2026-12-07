class Domain < ApplicationRecord
  include AttachmentSerializable

  ILM_NAME = "ilm"

  def self.default
    find_by(is_default: true)
  end

  has_one_attached :logo, service: Rails.application.config.public_storage
  has_one_attached :art_work, service: Rails.application.config.public_storage
  has_one_attached :podcast_artwork, service: Rails.application.config.public_storage
  has_one_attached :favicon_ico, service: Rails.application.config.public_storage
  has_one_attached :favicon_png, service: Rails.application.config.public_storage
  has_one_attached :favicon_svg, service: Rails.application.config.public_storage
  has_one_attached :apple_touch_icon, service: Rails.application.config.public_storage
  has_many :domain_assignments, dependent: :destroy
  has_many :scholars, foreign_key: :default_domain_id, dependent: :nullify
  has_many :site_scholars, class_name: "Scholar", foreign_key: :site_domain_id, dependent: :nullify
  has_many :enrollments, dependent: :restrict_with_error
  has_many :certificates, dependent: :restrict_with_error

  validate :template_name_must_be_valid
  validates :youtube_url, :x_url, format: { with: %r{\Ahttps?://\S+\z}, allow_blank: true }

  # 3ilm.org: the library of many scholars, as opposed to one scholar's site.
  def hub?
    name == ILM_NAME
  end

  def site_name
    title.presence || name.presence || host
  end

  def self.find_by_host(host)
    find_by(host: host)
  end

  # Portless worktree URLs (e.g. almaktabah-<branch>.localhost) match no
  # Domain row; development falls back to the main seeded site.
  def self.for_request_host(host)
    find_by_host(host) || (find_by_host("127.0.0.1") if Rails.env.development?)
  end

  scope :with_published_program, -> {
    where(id: DomainAssignment.where(assignable_type: "Program", assignable_id: Program.published.select(:id)).select(:domain_id))
  }

  # Learner sign-up, enrollment and reminders run on a site only once it has a
  # published program; LEARNERS_ENABLED stays the global kill switch.
  def learners_enabled?
    Rails.configuration.x.learners_enabled && self.class.with_published_program.exists?(id)
  end

  # Existing learners keep their sign-in, progress and certificates while the
  # site's program is unpublished for a while.
  def learner_accounts?
    Rails.configuration.x.learners_enabled && domain_assignments.exists?(assignable_type: "Program")
  end

  def assigned_items
    domain_assignments.includes(:assignable)
  end

  def has_custom_css?
    custom_css.present?
  end

  def has_custom_favicons?
    favicon_ico.present? || favicon_png.present? || favicon_svg.present? || apple_touch_icon.present?
  end

  def should_auto_generate_favicons?
    logo.attached? && !has_custom_favicons?
  end

  def self.available_templates
    template_dirs = []

    templates_path = Rails.root.join("app", "views", "templates")
    if Dir.exist?(templates_path)
      template_dirs = Dir.glob("#{templates_path}/*").select { |f| File.directory?(f) }.map { |dir| File.basename(dir) }
    end

    ([ "default" ] + template_dirs).uniq.sort
  end

  def template_path
    return "templates/#{template_name}" if template_name.present? && template_name != "default"
    nil
  end

  def template_name_must_be_valid
    return false if template_name.blank?
    return false if !self.class.available_templates.include?(template_name)
    true
  end

  # Podcast methods
  def podcast_enabled?
    podcast_enabled && podcast_title.present? && podcast_owner_email.present?
  end

  def podcast_artwork_url
    # Use override URL if provided (must have proper extension like .jpg or .png)
    return podcast_artwork_url_override if podcast_artwork_url_override.present?

    # Fall back to attachment
    return nil unless podcast_artwork.attached?
    attachment_url(podcast_artwork)
  end

  def podcast_details
    {
      title: podcast_title,
      author: podcast_author.presence || podcast_title,
      description: podcast_description.presence || "Podcast from #{name}",
      website_url: "https://#{host}/",
      language: podcast_language.presence || "ar",
      owner_name: podcast_owner_name.presence || podcast_author.presence || podcast_title,
      owner_email: podcast_owner_email,
      artwork_url: podcast_artwork_url,
      category: podcast_category.presence || "Religion & Spirituality",
      subcategory: podcast_subcategory
    }
  end
end
