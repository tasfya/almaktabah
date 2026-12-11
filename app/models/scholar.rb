class Scholar < ApplicationRecord
  include Publishable
  include Sluggable

  has_many :user_scholars, dependent: :destroy
  has_many :users, through: :user_scholars
  has_many :articles, foreign_key: :author_id, dependent: :restrict_with_error
  has_many :books, foreign_key: :author_id, dependent: :restrict_with_error
  has_many :lectures, dependent: :restrict_with_error
  has_many :series, dependent: :restrict_with_error
  has_many :fatwas, dependent: :restrict_with_error
  has_many :news, dependent: :restrict_with_error
  belongs_to :default_domain, class_name: "Domain", optional: true
  # The scholar's own site: new content is assigned there too, while the
  # canonical URL stays on default_domain (or the ilm site).
  belongs_to :site_domain, class_name: "Domain", optional: true
  has_rich_text :bio

  friendly_id :name, use: [ :slugged, :history, :sequentially_slugged ]

  # The scholar's own site, never the hub.
  def own_site_domain
    [ site_domain, default_domain ].compact.find { |domain| !domain.hub? }
  end

  # Helper method to get full name
  def name
    "#{full_name}".strip
  end

  # Alias for search results consistency
  alias_method :title, :name

  def self.ransackable_attributes(auth_object = nil)
    [ "created_at", "first_name", "id", "last_name", "updated_at" ]
  end

  def self.ransackable_associations(auth_object = nil)
    []
  end


  def normalize_friendly_id(value, sep: "-")
    normalize_for_slug(value, sep:)
  end

  protected

  def should_generate_new_friendly_id?
    will_save_change_to_full_name? || slug.blank?
  end
end
