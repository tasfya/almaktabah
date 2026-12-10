class Avo::Resources::Lesson < Avo::BaseResource
  self.title = :title
  self.includes = [ :series ]
  self.extra_params = [ :position ]
  self.search = {
    query: -> {
      query.ransack(
        id_eq: params[:q],
        title_cont: params[:q],
        description_cont: params[:q],
        m: "or"
      ).result(distinct: false)
    }
  }
  self.default_view_type = :table
  self.visible_on_sidebar = true

  def filters
    filter  Avo::Filters::AutoFilter
    filter  Avo::Filters::ScholarFilter
    filter  Avo::Filters::SeriesTitleFilter
    filter  Avo::Filters::PublishedFilter
    filter  Avo::Filters::DateRangeFilter
  end


  def fields
    field :id, as: :id, sortable: true
    field :series, as: :belongs_to, searchable: true, sortable: true
    field :title, as: :text, sortable: true, searchable: true
    field :description, as: :textarea, searchable: true
    field :content, as: :trix
    field :published, as: :boolean, sortable: true
    field :published_at, as: :date_time, help: "The date and time when this lesson was published", hide_on: [ :new, :edit ], sortable: true
    field :youtube_url, as: :text, help: "YouTube URL for video lessons"
    field :position, as: :number, help: "Position in the series", sortable: true
    field :video_url, as: :text, help: "URL for video lessons"
    field :thumbnail, as: :file, accept: "image/*", max_size: 5.megabytes
    field :audio, as: :file, accept: "audio/*", max_size: 10.megabytes
    field :video, as: :file, accept: "video/*", max_size: 100.megabytes
    field :generated_video, as: :file, accept: "video/*", max_size: 100.megabytes, hide_on: [ :new, :edit ], readonly: true
    field :final_audio, as: :file, accept: "audio/*", max_size: 10.megabytes, hide_on: [ :new, :edit ], readonly: true
    field :final_audio_key, as: :text, hide_on: [ :new, :edit ], readonly: true do
      record.final_audio.key if record.final_audio.attached?
    end
    field :final_audio_player, as: :text, hide_on: [ :new, :edit, :index ], readonly: true, format_using: -> {
      if record.final_audio.attached?
        url = AttachmentSerializable.public_media_url(record.final_audio.key)
        "<audio controls src=\"#{url}\" style=\"width: 100%;\"></audio>".html_safe
      end
    }

    field :created_at, as: :date_time, hide_on: [ :new, :edit ], sortable: true
    field :updated_at, as: :date_time, hide_on: [ :new, :edit ], sortable: true
  end

  def actions
    action Avo::Actions::GenerateVideo
    action Avo::Actions::PublishLesson
    action Avo::Actions::UnpublishLesson
  end
end
