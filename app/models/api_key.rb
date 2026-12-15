# A contributor's own key to the transcription API, revocable without touching
# anyone else's. Only its digest is stored: the key is shown once, when created.
class ApiKey < ApplicationRecord
  validates :name, presence: true, uniqueness: true

  scope :active, -> { where(revoked_at: nil) }

  def self.issue!(name)
    token = "amk_#{SecureRandom.urlsafe_base64(32)}"
    create!(name: name, token_digest: digest(token))
    token
  end

  def self.authenticate(token)
    return if token.blank?

    active.find_by(token_digest: digest(token))&.tap do |key|
      key.update_columns(last_used_at: Time.current) unless key.last_used_at&.after?(1.hour.ago)
    end
  end

  def self.digest(token)
    OpenSSL::Digest::SHA256.hexdigest(token)
  end

  def revoke!
    update!(revoked_at: Time.current) unless revoked_at
  end
end
