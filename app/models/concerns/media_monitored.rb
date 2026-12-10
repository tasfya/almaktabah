# Records whose page plays media, checked by MediaMonitor.
module MediaMonitored
  extend ActiveSupport::Concern

  included do
    has_one :media_check, as: :record, dependent: :delete

    attr_accessor :media_monitor_toggling

    after_update :hand_back_to_human, if: :human_visibility_change?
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

  def human_visibility_change?
    !media_monitor_toggling && (saved_change_to_published? || (respond_to?(:duplicate_of_id) && saved_change_to_duplicate_of_id?))
  end

  # Someone published or unpublished the record by hand (or marked it a
  # copy): the monitor no longer owns its visibility, and it starts counting
  # failures afresh, so a record republished by hand needs two new failed
  # checks before the monitor hides it again.
  def hand_back_to_human
    MediaCheck.where(record: self).update_all(hidden_at: nil, original_published_at: nil, status: nil, failures: 0)
  end
end
