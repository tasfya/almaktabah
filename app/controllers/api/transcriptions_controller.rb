# frozen_string_literal: true

module Api
  class TranscriptionsController < BaseController
    TRANSCRIBABLE_TYPES = %w[Lecture Lesson Fatwa].freeze
    PRIORITY_CURSOR = /\A(#{TRANSCRIBABLE_TYPES.join("|")}),([\d :.-]+),(\d+)\z/

    def pending
      return pending_by_priority if params[:order] == "priority"

      limit = (params[:limit] || 20).to_i
      resource_type = params[:type]&.capitalize
      scholar_id = params[:scholar_id]

      # Ids are per table, so one cursor cannot page across types.
      if params[:after_id].present? && !TRANSCRIBABLE_TYPES.include?(resource_type)
        return render json: { error: "after_id needs a type" }, status: :unprocessable_entity
      end

      results = []

      types_to_query = resource_type.present? && TRANSCRIBABLE_TYPES.include?(resource_type) ?
                       [ resource_type ] : TRANSCRIBABLE_TYPES

      types_to_query.each do |type|
        break if results.size >= limit

        klass = type.constantize
        remaining = limit - results.size

        # Only include items with final_audio (public R2 storage). In id order,
        # replacing Lesson's position scope, so a worker can resume from
        # after_id: a file it could not transcribe would otherwise come back
        # on every call.
        records = klass
          .where(published: true, transcription_json: [ nil, "" ])
          .joins(:final_audio_attachment)
          .reorder(:id)
        records = records.where("#{klass.table_name}.id > ?", params[:after_id].to_i) if params[:after_id].present?

        # Filter by scholar_id if provided
        if scholar_id.present?
          records = apply_scholar_filter(records, type, scholar_id)
        end

        records = records.limit(remaining)

        records.each do |record|
          item = pending_item(record)
          results << item if item
        end
      end

      render json: { pending: results, count: results.size }
    end

    def upload
      type = params[:type]&.capitalize
      unless TRANSCRIBABLE_TYPES.include?(type)
        return render json: { error: "Invalid type" }, status: :unprocessable_entity
      end

      record = type.constantize.find(params[:id])

      unless params[:transcription_json].present?
        return render json: { error: "No transcription data provided" }, status: :unprocessable_entity
      end

      # Validate JSON structure
      begin
        parsed = JSON.parse(params[:transcription_json])
        unless parsed.is_a?(Hash) && parsed["segments"].is_a?(Array)
          return render json: { error: "Invalid transcription format" }, status: :unprocessable_entity
        end
      rescue JSON::ParserError
        return render json: { error: "Invalid JSON" }, status: :unprocessable_entity
      end

      if @contributor_key && params[:replace] == "true"
        return render json: { error: "This key cannot replace a transcript" }, status: :forbidden
      end

      if record.transcription_json.present? && params[:replace] != "true"
        return render json: { error: "Already transcribed" }, status: :conflict
      end

      # Skips validations so a legacy record that fails its own does not lose
      # the transcript, but keeps callbacks: the transcript is indexed.
      record.transcription_json = params[:transcription_json]
      record.save!(validate: false)

      render json: { success: true, id: record.id, type: type }
    end

    private

    # Contributors' own keys open these endpoints and no others.
    def authenticate_api_token!
      @contributor_key = ApiKey.authenticate(bearer_token)
      super unless @contributor_key
    end

    # The order in which ElevenLabsCreditSpendJob works: by type, then newest
    # first. Pages with next_cursor, which is null on the last page.
    def pending_by_priority
      cursor = params[:cursor].to_s.presence
      cursor_type, published_at, id = PRIORITY_CURSOR.match(cursor)&.captures if cursor
      return render json: { error: "Invalid cursor" }, status: :unprocessable_entity if cursor && !cursor_type

      types = ElevenLabsCreditSpendJob::MODEL_ORDER
      types = types.drop_while { |klass| klass.name != cursor_type } if cursor
      types = types.select { |klass| klass.name == params[:type].capitalize } if TRANSCRIBABLE_TYPES.include?(params[:type]&.capitalize)
      limit = (params[:limit] || 20).to_i.clamp(1, 200)

      records = []
      types.each do |klass|
        break if records.size >= limit

        scope = ElevenLabsCreditSpendJob.candidates(klass)
        scope = scope.where("(#{klass.table_name}.published_at, #{klass.table_name}.id) < (?, ?)", published_at, id.to_i) if klass.name == cursor_type
        records.concat(scope.limit(limit - records.size))
      end

      render json: {
        pending: records.filter_map { |record| pending_item(record) },
        count: records.size,
        next_cursor: (priority_cursor(records.last) if records.size == limit)
      }
    end

    # Carries published_at exactly as SQLite stores it: it compares as text,
    # with and without microseconds, so a reformatted value would skip or
    # repeat the many records that share one timestamp.
    def priority_cursor(record)
      "#{record.class.name},#{record.published_at_before_type_cast},#{record.id}"
    end

    def pending_item(record)
      audio_url = build_audio_url(record)
      { id: record.id, type: record.class.name, title: record.title, audio_url: audio_url } if audio_url
    end

    def apply_scholar_filter(records, type, scholar_id)
      case type
      when "Lecture"
        records.where(scholar_id: scholar_id)
      when "Lesson"
        records.joins(:series).where(series: { scholar_id: scholar_id })
      when "Fatwa"
        records.where(scholar_id: scholar_id)
      else
        records
      end
    end

    def build_audio_url(record)
      return nil unless record.respond_to?(:final_audio) && record.final_audio.attached?

      # Use the public R2 URL directly
      record.attachment_url(record.final_audio)
    end
  end
end
