# frozen_string_literal: true

module RequestHelpers
  def html
    Nokogiri::HTML(response.body)
  end

  # [name, href] for each rendered breadcrumb after the home link that every
  # page starts with; href is nil for the current page.
  def breadcrumb_trail
    crumbs = html.css(".breadcrumbs li").map do |li|
      link = li.at_css("a")
      [ li.text.strip, link&.[]("href") ]
    end
    crumbs.first&.last == root_path ? crumbs.drop(1) : crumbs
  end

  def count_queries(&block)
    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    queries
  end

  def search_page_rendered?
    html.at_css("turbo-frame#search_content").present?
  end
end

RSpec.configure do |config|
  config.include RequestHelpers, type: :request
end
