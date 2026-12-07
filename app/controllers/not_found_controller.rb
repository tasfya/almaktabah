# Paths no route matches: the site's own Arabic page, so the visitor keeps
# the header, search and a way back. Hosts with no Domain get the plain 404
# from set_domain.
class NotFoundController < ApplicationController
  skip_forgery_protection

  def show
    no_store
    set_meta_tags(title: t("not_found_page.title"), noindex: true)
    render formats: :html, status: :not_found
  end
end
