module ApplicationHelper
  include Pagy::Frontend
  include FaviconHelper

  CONTENT_TYPE_ROUTES = {
    "book" => :books_path,
    "lecture" => :lectures_path,
    "series" => :series_index_path,
    "fatwa" => :fatwas_path,
    "news" => :news_index_path,
    "article" => :articles_path
  }.freeze

  CONTENT_TYPE_NAV_KEYS = {
    "book" => "books",
    "lecture" => "lectures",
    "series" => "scientific_series",
    "fatwa" => "fatwas",
    "news" => "news",
    "article" => "articles"
  }.freeze

  def available_content_types
    @available_content_types ||= DomainContentTypesService.for_domain(@domain&.id)
  end

  # Domain-level only: the header and footer are part of publicly cached pages.
  def programs_nav?
    return @programs_nav if defined?(@programs_nav)

    @programs_nav = @domain.present? && @domain.learners_enabled?
  end

  # Learner pages are never edge-cached, so this may vary per user.
  def learner_signup_open?
    @domain&.learners_enabled? || current_user&.admin?
  end

  def content_type_path(type)
    route_method = CONTENT_TYPE_ROUTES[type]
    return root_path unless route_method

    send(route_method)
  end

  def content_type_nav_key(type)
    CONTENT_TYPE_NAV_KEYS[type] || type.to_s
  end

  def parse_integer(value)
    Integer(value) rescue nil
  end

 def parse_datetime(value)
    return nil unless value.present?
    return value if value.is_a?(DateTime) || value.is_a?(Time)
    DateTime.parse(value.to_s) rescue nil
  end

  def attach_from_url(record, attachment_name, url, content_type: nil)
    return if url.blank?

    Rails.logger.info "Enqueuing media download for #{attachment_name} from #{url} for record ##{record.id}"
    MediaDownloadJob.perform_now(
      record,
      attachment_name,
      url,
      content_type
    )
  end

  def format_date(date, format = :long)
    return unless date.present?

    l(date, format: format)
  end

  def site_info
    {
      name: @domain&.title,
      support_email: "",
      twitter_url: @domain&.x_url.presence,
      youtube_url: @domain&.youtube_url.presence
    }
  end

  def series_page_path(scholar, series, page)
    series_path(scholar, series, page: (page if page > 1))
  end

  def pagy_url_for(pagy, page)
    params = request.query_parameters.merge(page: page)
    url_for(params)
  end

  def format_duration(seconds)
    return "0:00" if seconds.nil? || seconds <= 0

    minutes = seconds / 60
    remaining_seconds = seconds % 60
    format("%d:%02d", minutes, remaining_seconds)
  end

  # js_api lets the page pause the embed when the audio starts, and hear when
  # it plays (youtube_embed.js); origin is the page those messages go to.
  def youtube_embed_url(url, js_api: false)
    video_id = youtube_video_id(url)
    return unless video_id

    embed = "https://www.youtube.com/embed/#{video_id}"
    js_api ? "#{embed}?#{{ enablejsapi: 1, origin: request.base_url }.to_query}" : embed
  end

  # "videoseries" is the 11-character path of a playlist embed, not a video.
  YOUTUBE_VIDEO_ID = %r{
    \A(?:https?://)?
    (?:
      (?:[\w-]+\.)?youtube(?:-nocookie)?\.com/(?:(?:embed|shorts|live|v)/|watch/?\?(?:[^#\s]*&)?v=)
      |
      (?:www\.)?youtu\.be/
    )
    (?!videoseries)([\w-]{11})(?![\w-])
  }x

  def youtube_video_id(url)
    url.to_s.strip[YOUTUBE_VIDEO_ID, 1]
  end

  def slugify_arabic(text)
    return unless text.present?

    text.downcase.gsub(/[^ا-ي0-9\s]/i, "").gsub(/\s+/, "-")
  end

  def active_link_class(path, base_class = "sidebar-link")
    current_path = request.path
    if path == root_path
      return "#{base_class} active" if current_path == root_path
      return base_class
    end

    if current_path.start_with?(path)
      "#{base_class} active"
    else
      base_class
    end
  end


  def resource_share_url(resource)
    case resource
    when Lesson
      series = resource.series
      scholar = series&.scholar
      return series_lesson_url(scholar, series, resource) if series && scholar
    when Lecture
      return lecture_url(resource.scholar, resource, kind: resource.kind_for_url)
    when Article
      return article_url(resource.scholar, resource)
    when Book
      return book_url(resource.scholar, resource)
    when Series
      return series_url(resource.scholar, resource)
    when Fatwa
      return fatwa_url(resource.scholar, resource)
    when News
      return news_url(resource.scholar, resource)
    end
    polymorphic_url(resource)
  end

  def resource_path_for(resource)
    case resource
    when Lesson
      series = resource.series
      scholar = series&.scholar
      return series_lesson_path(scholar, series, resource) if series && scholar
    when Lecture
      return lecture_path(resource.scholar, resource, kind: resource.kind_for_url)
    when Article
      return article_path(resource.scholar, resource)
    when Book
      return book_path(resource.scholar, resource)
    when Series
      return series_path(resource.scholar, resource)
    when Fatwa
      return fatwa_path(resource.scholar, resource)
    when News
      return news_path(resource.scholar, resource)
    end
    polymorphic_path(resource)
  end

  def direct_download_url(attachment)
    return nil unless attachment&.attached?

    service_name = attachment.service.name

    if attachment.service.respond_to?(:url) && service_name == :public_media_hetzner
      attachment.url
    elsif service_name == :public_media_aws
      AttachmentSerializable.public_media_url(attachment.blob.key)
    else
      rails_blob_url(attachment, disposition: "attachment")
    end
  end

  # rails_icons reads and parses the SVG file on every call; a long list repeats
  # the same few icons per row, so reuse the markup within the request.
  def icon(name, **options)
    (@icon_svgs ||= {})[[ name, options ]] ||= super
  end

  # strip_tags returns entity-encoded text, and truncate escapes again whenever
  # it cuts, so decode in between to escape exactly once.
  def plain_excerpt(html, length:)
    truncate(CGI.unescapeHTML(strip_tags(html.to_s)), length: length)
  end
end
