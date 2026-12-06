# frozen_string_literal: true

# Serves the current site's SVG favicon from the app origin. Active Storage
# stores SVG uploads as a binary attachment (an SVG can carry script), which
# browsers refuse as an icon. This endpoint serves only the Domain's own
# favicon_svg, as an image, with a policy that keeps any script or external
# load inert even when the URL is opened directly.
#
# It skips ApplicationController so it touches no session (no cookie) and
# stays cacheable by the CDN.
class FaviconsController < ActionController::Base
  # Set by hand: the app-wide policy adds a style-src nonce, which would make
  # browsers ignore 'unsafe-inline' and drop the SVG's inline styles.
  CONTENT_SECURITY_POLICY = "default-src 'none'; style-src 'unsafe-inline'; sandbox"

  def svg
    icon = Domain.for_request_host(request.host)&.favicon_svg
    return head(:not_found) unless icon&.attached? && icon.content_type == "image/svg+xml"

    data = icon.download
    response.headers["Content-Security-Policy"] = CONTENT_SECURITY_POLICY
    response.headers["X-Content-Type-Options"] = "nosniff"
    expires_in 1.year, public: true
    send_data data, type: "image/svg+xml", disposition: "inline"
  rescue ActiveStorage::FileNotFoundError
    head :not_found
  end
end
