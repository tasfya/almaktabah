module ScholarsHelper
  # On the hub a scholar's name links to their landing page; a scholar's own
  # site is all theirs, so the name stays plain text there. Search cards sit
  # inside Turbo frames, so the link leaves them for the whole page.
  def scholar_name_link(name, slug, **options)
    return name if name.blank? || slug.blank? || !@domain&.hub?

    link_to name, scholar_path(slug), **options.except(:class), class: [ "link link-hover", *options[:class] ].join(" "), data: { turbo_frame: "_top" }
  end

  # The scholar's own site when they have one, else their landing page here.
  def scholar_home_url(scholar)
    site = scholar.own_site_domain
    site && site != @domain ? "#{request.protocol}#{site.host}/" : scholar_path(scholar)
  end

  def scholar_listing_path(type, scholar)
    "#{content_type_path(type)}?#{{ scholars: [ scholar.name ] }.to_query}"
  end

  def scholar_content_types(counts)
    ApplicationHelper::CONTENT_TYPE_ROUTES.keys.filter_map { |type| [ type, counts[type] ] if counts[type].to_i.positive? }
  end
end
