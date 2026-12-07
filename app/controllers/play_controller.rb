class PlayController < ApplicationController
  before_action :set_resource, only: [ :show ]

  def show
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: turbo_stream.update("audio-player", render_to_string(partial: "play/player_content", locals: { resource: @resource, next_url: next_play_url }))
      end
      format.html { render "play/show", locals: { resource: @resource } }
    end
  end

  def stop
    render turbo_stream: turbo_stream.update("audio-player", "")
  end

  private

  # A lesson's player goes on to the next lesson of its series when it ends,
  # if that lesson has audio.
  def next_play_url
    return unless @resource.is_a?(Lesson)

    next_lesson = @resource.next_in_series(@domain.id)
    play_path(resource_type: "lesson", id: next_lesson.id) if next_lesson&.has_any_audio?
  end

  def set_resource
    resource_type = params[:resource_type].classify
    resource_class = resource_class(resource_type)
    @resource = resource_class.for_domain_id(@domain.id).published.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render_record_not_found(t("messages.#{params[:resource_type]}_not_found"), root_path)
  rescue NameError
    render_record_not_found(t("messages.invalid_resource"), root_path)
  end

  def resource_class(resource_type)
    valid_resource_types = %w[Lesson Lecture Fatwa]
    if valid_resource_types.include?(resource_type)
      resource_type.constantize
    else
      raise NameError, "Invalid resource type: #{resource_type}"
    end
  end
end
