module MediaHandler
  extend ActiveSupport::Concern

  included do
    has_one_attached :generated_video
    after_save :process_media_files
  end

  def video?
    video.attached?
  end

  def audio?
    audio.attached?
  end

  def final_audio?
    final_audio.attached?
  end

  def media_type
    if video?
      I18n.t("common.video")
    elsif audio?
      I18n.t("common.audio")
    else
      nil
    end
  end

  private

  def process_media_files
    return if try(:media_monitor_toggling)
    return unless audio.attached?
    return if final_audio.attached?

    AudioOptimizationJob.perform_later(self)
  end
end
