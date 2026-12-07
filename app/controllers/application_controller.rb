class ApplicationController < ActionController::Base
  before_action :setup_breadcrumbs
  before_action :set_domain
  before_action :set_default_meta_tags
  before_action :latest_news
  after_action { pagy_headers_merge(@pagy) if @pagy }
  include BreadcrumbHelper
  include Pagy::Backend
  include ViewResolver
  include PendingEnrollment

  protected

  def after_sign_in_path_for(resource)
    return super unless resource.is_a?(Learner)

    stored = stored_location_for(resource)
    complete_pending_enrollment(resource) || stored || learner_dashboard_path
  end

  # Cache for Cloudflare edge and browser
  # Show pages: 1 week (content rarely changes)
  # Index pages: 1 day (may have new items)
  # Skipped when caching is off (development, unless `rails dev:cache`), so the
  # browser doesn't keep showing a stale page after a template edit.
  def cache_page(duration: 1.week)
    return unless perform_caching

    expires_in duration, public: true, stale_while_revalidate: 1.hour
  end

  # Admins see unpublished programs too, to try them before they go live.
  def visible_programs
    programs = Program.for_domain_id(@domain.id)
    current_user&.admin? ? programs : programs.published
  end

  def set_domain
    @domain = Domain.for_request_host(request.host)
    Current.domain = @domain
    Current.request_url_options = { host: request.host, port: request.optional_port, protocol: request.protocol }
    return render_not_found if @domain.nil? && !devise_controller?

    @logo_url = url_for(@domain.logo) if @domain&.logo.present?
  end

  def render_not_found
    render file: Rails.public_path.join("404.html"), status: :not_found, layout: false, content_type: "text/html"
  end

  # The site's Arabic 404 page, for paths that match nothing on this site.
  def render_page_not_found
    no_store
    set_meta_tags(title: t("not_found_page.title"), noindex: true)
    render "not_found/show", formats: :html, status: :not_found
  end

  # A scholar site lists only its scholars' records. A published record it
  # does not serve moves permanently to its canonical site, when that site
  # serves it, so URLs the site once listed keep working.
  def redirect_to_serving_site(scope)
    return false unless scope && scholar_site?

    record = scope.published.friendly.find(params[:id])
    target = canonical_domain_for(record)
    return false if target == @domain || target.host.blank?

    port = ":#{request.port}" unless request.standard_port?
    redirect_to "#{request.protocol}#{target.host}#{port}#{request.fullpath}", status: :moved_permanently, allow_other_host: true
    true
  rescue ActiveRecord::RecordNotFound
    false
  end

  def scholar_site?
    @domain && Scholar.where(site_domain_id: @domain.id).or(Scholar.where(default_domain_id: @domain.id)).exists?
  end

  # A real 404 (not a redirect to the listing) so search engines drop the URL.
  # Never cached: the record may be published later.
  def render_record_not_found(message, back_path)
    no_store
    @not_found_message = message
    @not_found_back_path = back_path
    set_meta_tags(title: message)
    render "shared/not_found", status: :not_found
  end

  def setup_breadcrumbs
    cleanup_old_breadcrumbs(24) # Remove breadcrumbs older than 24 hours
    set_breadcrumb_limits(8) # Keep max 8 breadcrumbs

    if (controller_name == "home" && action_name == "index") || controller_path.start_with?("devise/")
      reset_breadcrumbs
    end
  end

  def latest_news
    return unless @domain

    @latest_news ||= News.includes(:scholar).for_domain_id(@domain.id).published.order(published_at: :desc).limit(5)
  end

  def set_default_meta_tags
    site_name = @domain&.title.presence || request.host
    set_meta_tags(
      site: site_name,
      description: @domain&.description.presence,
      reverse: true,
      separator: "|",
      og: {
        site_name: site_name,
        type: "website",
        locale: "ar_AR"
      },
      twitter: {
        card: "summary_large_image"
      }
    )
  end

  def noindex_page?
    (params[:page].present? && params[:page].to_i > 1) ||
      params[:q].present? ||
      params[:scholars].present? ||
      params[:topics].present? ||
      params[:content_types].present?
  end

  def set_noindex_meta_tags(empty: false)
    set_meta_tags(noindex: true, follow: true) if noindex_page? || empty
  end

  # The scholar's default domain, else the ilm domain, as long as that site
  # serves the record; otherwise the requesting site, so the canonical never
  # points at a page that 404s.
  def canonical_domain_for(resource)
    scholar = resource.try(:scholar)
    return @domain unless scholar

    target = scholar.default_domain || ilm_domain || @domain
    return target if target == @domain

    @canonical_served ||= {}
    served = @canonical_served.fetch([ resource, target.id ]) { @canonical_served[[ resource, target.id ]] = resource.served_on?(target) }
    served ? target : @domain
  end

  def canonical_url_for(resource = nil)
    domain = resource ? canonical_domain_for(resource) : @domain
    if domain&.host.present? && domain.host != request.host
      "#{request.protocol}#{domain.host}#{":#{request.port}" unless request.standard_port?}#{request.path}"
    else
      request.original_url.split(/[?#]/).first
    end
  end
  helper_method :canonical_url_for

  def slug_mismatch?(param_key, record)
    value = params[param_key]
    return false if value.nil?
    value != record.slug && value != record.id.to_s
  end

  def ilm_domain
    Rails.cache.fetch("ilm_domain", expires_in: 1.hour) do
      Domain.find_by(name: Domain::ILM_NAME)
    end
  end
end
