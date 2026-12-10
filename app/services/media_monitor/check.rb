# frozen_string_literal: true

module MediaMonitor
  # Checks what a record's page plays: its audio (final_audio, else audio), its
  # video attachment, and its YouTube embed when no video is attached, which is
  # what the show pages render. A page with none of these and no text to read
  # is broken too; a page with text is at worst partly broken.
  class Check
    Item = Data.define(:media, :outcome, :reason)

    Result = Data.define(:items, :decoded_blob_id) do
      def broken_items = items.select { _1.outcome == :broken }
      # Media that plays; readable text doesn't count.
      def playable? = items.any? { _1.outcome == :ok && _1.media != "text" }

      # ok: nothing is broken. broken: nothing on the page plays.
      # partial: something is broken next to something that plays or that
      # could not be checked. nil: only inconclusive answers.
      def status
        if broken_items.empty?
          items.all? { _1.outcome == :ok } ? "ok" : nil
        elsif items.all? { _1.outcome == :broken }
          "broken"
        else
          "partial"
        end
      end

      def youtube_outcome = items.find { _1.media == "youtube" }&.outcome
      def problems = broken_items.map { { "media" => _1.media, "reason" => _1.reason } }
    end

    def self.call(record, decoded_blob_id: nil) = new(record, decoded_blob_id:).call

    def initialize(record, decoded_blob_id:)
      @record = record
      @decoded_blob_id = decoded_blob_id
    end

    def call
      items = []
      items << audio if @record.has_any_audio?
      items << video if @record.video.attached?
      items << youtube if !@record.video.attached? && @record.try(:youtube_url).present?
      if items.empty? && !@record.readable_text?
        items << Item.new(media: "page", outcome: :broken, reason: "nothing to play: no audio, video or YouTube link")
      end
      # A page whose text can still be read is never "nothing works".
      items << Item.new(media: "text", outcome: :ok, reason: nil) if @record.readable_text?
      Result.new(items:, decoded_blob_id: @decoded_blob_id)
    end

    private

    def audio
      attachment = @record.best_audio
      url = @record.attachment_url(attachment)
      return stored_item("audio", attachment) unless absolute?(url)

      needs_decode = attachment.blob_id != @decoded_blob_id
      answer, bytes = Probe.fetch(url, sample: needs_decode)
      if answer.ok? && needs_decode
        answer = Probe.decodable(bytes, url:, content_type: attachment.content_type)
        @decoded_blob_id = attachment.blob_id if answer.ok?
      end
      item("audio", answer)
    end

    def video
      url = @record.attachment_url(@record.video)
      return stored_item("video", @record.video) unless absolute?(url)

      item("video", Probe.fetch(url).first)
    end

    def youtube
      item("youtube", Probe.youtube(ApplicationController.helpers.youtube_video_id(@record.youtube_url)))
    end

    # Storage without a public URL (local disk in development).
    def stored_item(media, attachment)
      exists = attachment.blob.service.exist?(attachment.blob.key)
      Item.new(media:, outcome: exists ? :ok : :broken, reason: (exists ? nil : "stored file missing"))
    end

    def item(media, answer)
      Item.new(media:, outcome: answer.outcome, reason: answer.reason)
    end

    def absolute?(url) = url.to_s.match?(%r{\Ahttps?://})
  end
end
