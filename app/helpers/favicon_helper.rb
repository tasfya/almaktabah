module FaviconHelper
  APPLE_TOUCH_ICON_SIZES = %w[180x180 152x152 144x144 120x120 114x114 76x76 72x72 60x60 57x57].freeze
  PNG_ICON_SIZES = %w[192x192 32x32 16x16].freeze

  def favicon_ico_url
    return url_for(@domain.favicon_ico) if @domain&.favicon_ico&.present?
    nil
  end

  def favicon_png_url
    return url_for(@domain.favicon_png) if @domain&.favicon_png&.present?
    nil
  end

  # Versioned by blob id so a new upload gets a new URL past the long cache.
  def favicon_svg_url
    icon = @domain&.favicon_svg
    return favicon_svg_path(v: icon.blob.id) if icon&.attached? && icon.content_type == "image/svg+xml"
    nil
  end

  def apple_touch_icon_url
    return url_for(@domain.apple_touch_icon) if @domain&.apple_touch_icon&.present?
    nil
  end

  # A link is rendered only for an attached icon: an icon link without href
  # is invalid and makes browsers skip to the bundled /favicon.ico anyway.
  def favicon_link_tags
    ico = favicon_ico_url
    png = favicon_png_url
    svg = favicon_svg_url
    apple = apple_touch_icon_url

    tags = []
    tags << tag.link(rel: "icon", href: ico, type: "image/x-icon") if ico
    tags << tag.link(rel: "icon", href: png, type: "image/png") if png
    tags << tag.link(rel: "icon", href: svg, type: "image/svg+xml") if svg

    # Apple touch icon for iOS (critical for iPhone lock screen display)
    APPLE_TOUCH_ICON_SIZES.each { |size| tags << tag.link(rel: "apple-touch-icon", href: apple, sizes: size) } if apple

    # Android Chrome icons
    PNG_ICON_SIZES.each { |size| tags << tag.link(rel: "icon", href: png, sizes: size, type: "image/png") } if png

    # Web app manifest support for PWA
    tags << tag.meta(name: "apple-mobile-web-app-capable", content: "yes")
    tags << tag.meta(name: "apple-mobile-web-app-status-bar-style", content: "default")
    tags << tag.meta(name: "apple-mobile-web-app-title", content: site_info[:name])

    safe_join(tags)
  end
end
