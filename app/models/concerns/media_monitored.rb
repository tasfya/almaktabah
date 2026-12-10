# Records whose page plays media, checked by MediaMonitor.
module MediaMonitored
  extend ActiveSupport::Concern

  included do
    has_one :media_check, as: :record, dependent: :delete

    attr_accessor :media_monitor_toggling

    after_update :forget_monitor_hiding, if: -> { saved_change_to_published? && !media_monitor_toggling }
  end

  # The YouTube link the page shows: none while the monitor finds the video
  # private or deleted.
  def shown_youtube_url
    return unless respond_to?(:youtube_url)
    return if respond_to?(:youtube_hidden_at) && youtube_hidden_at

    youtube_url.presence
  end

  # Text a visitor can read when nothing plays.
  def readable_text?
    %i[content answer].any? { |name| respond_to?(name) && public_send(name).present? } ||
      (respond_to?(:pdf) && pdf.attached?)
  end

  private

  # Someone published or unpublished the record by hand: the monitor no
  # longer owns its visibility.
  def forget_monitor_hiding
    MediaCheck.where(record: self).where.not(hidden_at: nil).update_all(hidden_at: nil, original_published_at: nil)
  end
end
