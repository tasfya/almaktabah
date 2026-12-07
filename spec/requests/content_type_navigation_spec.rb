require "rails_helper"

RSpec.describe "Content sections in the site navigation", type: :request do
  include_context "with tenant domain"

  def chrome_hrefs
    page = Nokogiri::HTML(response.body)
    {
      desktop: page.css("header nav a").map { |a| a["href"] },
      mobile: page.css("#mobile-menu a").map { |a| a["href"] },
      footer: page.css("footer a").map { |a| a["href"] }
    }
  end

  it "links only the sections the site has content for" do
    allow(DomainContentTypesService).to receive(:for_domain).with(domain.id)
      .and_return([ { type: "fatwa", count: 3 }, { type: "series", count: 1 } ])
    allow(TypesenseSearch::HomeBrowseService).to receive(:new)
      .and_return(instance_double(TypesenseSearch::HomeBrowseService, call: empty_search_result))

    get root_path

    chrome_hrefs.each_value do |hrefs|
      expect(hrefs).to include(fatwas_path, series_index_path)
      expect(hrefs).not_to include(books_path, lectures_path, news_index_path, articles_path)
    end
  end
end
