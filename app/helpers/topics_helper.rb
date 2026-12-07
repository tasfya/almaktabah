module TopicsHelper
  def topic_catalog(type)
    (@topic_catalogs ||= {})[type] ||= TopicCatalog.for(@domain, type)
  end

  def topic_listing_path(type, topic)
    "#{content_type_path(type)}?#{{ topics: [ topic ] }.to_query}"
  end

  # The topic badge; a link to the listing filtered by that topic when the
  # site has more in it.
  def topic_chip(topic, type, css: "badge badge-outline badge-lg")
    return if topic.blank?
    return tag.span(topic, class: css) unless topic_catalog(type).browsable?(topic)

    link_to topic, topic_listing_path(type, topic), class: "#{css} hover:badge-primary", data: { turbo_frame: "_top", topic_chip: true }
  end
end
