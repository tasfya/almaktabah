module AttachmentSerializable
  extend ActiveSupport::Concern

  PUBLIC_MEDIA_HOST = "https://bucket.3ilm.org".freeze

  # Keys are file names: Arabic, spaces, and sometimes "?" or "#" when a file is
  # named after the question it answers. Each path segment is escaped so none of
  # it reads as a query or a fragment.
  def self.public_media_url(key)
    "#{PUBLIC_MEDIA_HOST}/#{key.split('/', -1).map { ERB::Util.url_encode(_1) }.join('/')}"
  end

  # TODO Mohamed clean up this code
  def attachment_url(attachment)
    return nil if attachment.nil?
    return nil unless attachment.attached?
    return nil if attachment.blob.new_record?

    service_name = attachment.service.name

    # Use direct S3 URL for better performance and CDN compatibility
    if attachment.service.respond_to?(:url) && service_name == :public_media_hetzner
      attachment.url
    elsif service_name == :public_media_aws
      AttachmentSerializable.public_media_url(attachment.blob.key)
    else
      # Fallback to Rails blob URL for other storage services
      Rails.application.routes.url_helpers.rails_blob_url(attachment, only_path: true)
    end
  end
end
