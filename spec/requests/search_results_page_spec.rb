# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Search results page", type: :request do
  let!(:domain) { create(:domain, host: "localhost") }
  let(:page_html) { Nokogiri::HTML(response.body) }

  before { host! "localhost" }

  def stub_mixed(results_by_query)
    allow(TypesenseSearch::MixedSearchService).to receive(:new) do |query:, **|
      instance_double(TypesenseSearch::MixedSearchService, call: results_by_query.fetch(query) { empty_mixed_search_result })
    end
  end

  def fatwa_hit(title) = build_search_hit(type: :fatwa, title: title)

  describe "heading" do
    before do
      stub_mixed("التوحيد" => build_mixed_search_result(hits: [ fatwa_hit("شرح كتاب التوحيد") ], total: 62))
      get root_path, params: { q: "التوحيد" }
    end

    it "names the query and the count, in the heading and the page title" do
      expect(page_html.at_css("h1").text.squish).to eq("نتائج البحث عن «التوحيد» (62)")
      expect(page_html.at_css("title").text).to include("نتائج البحث عن «التوحيد»")
    end

    it "has its own breadcrumb" do
      expect(page_html.css("nav.breadcrumbs li").map { |li| li.text.squish }).to eq([ "الرئيسية", "نتائج البحث" ])
    end
  end

  it "keeps the section name as heading on a listing page without a query" do
    stub_search = instance_double(TypesenseSearch::CollectionSearchService, call: build_search_result(hits_by_type: { fatwas: [] }, total: 0))
    allow(TypesenseSearch::CollectionSearchService).to receive(:new).and_return(stub_search)

    get fatwas_path

    expect(page_html.at_css("h1").text.squish).to eq(I18n.t("navigation.fatwas"))
  end

  it "says when the results only come close to the query" do
    result = build_mixed_search_result(hits: [ fatwa_hit("أحكام الصيام") ])
    result.relaxed = true
    stub_mixed("الصيامم" => result)

    get root_path, params: { q: "الصيامم" }

    expect(page_html.at_css("[data-search-relaxed]").text).to include("لا توجد نتائج مطابقة تمامًا لـ«الصيامم»")
  end

  describe "empty result" do
    it "offers the Arabic letters of a query typed on an English keyboard when they find something" do
      stub_mixed("الصلاة" => build_mixed_search_result(hits: [ fatwa_hit("الصلاة") ]))

      get root_path, params: { q: "hgwghm" }

      link = page_html.at_css("[data-search-did-you-mean] a")
      expect(link.text).to eq("الصلاة")
      expect(link["href"]).to include(CGI.escape("الصلاة"))
    end

    it "offers nothing when the converted query only comes close" do
      relaxed = build_mixed_search_result(hits: [ fatwa_hit("أخص") ])
      relaxed.relaxed = true
      stub_mixed("اخص فخ حقشغ" => relaxed)

      get root_path, params: { q: "how to pray" }

      expect(page_html.at_css("[data-search-did-you-mean]")).to be_nil
    end

    it "offers nothing when the converted query finds nothing either" do
      stub_mixed({})

      get root_path, params: { q: "prayer" }

      expect(page_html.at_css("[data-search-did-you-mean]")).to be_nil
    end

    it "lists the site's most used topics, linked to a search" do
      scholar = create(:scholar)
      other_site = create(:domain, host: "other.example.com")
      add = ->(category, site = domain) { create(:fatwa, category: category, scholar: scholar, audio: nil, video: nil).update!(domains: [ site ]) }
      2.times { add.("الصلاة") }
      [ "الزكاة", " الزكاه ", "الزكاة" ].each(&add)
      3.times { add.("غير مصنف") }
      add.("الحج")
      2.times { add.("خارج الموقع", other_site) }
      stub_mixed({})

      get root_path, params: { q: "prayer" }

      links = page_html.css("[data-search-popular-topics] a")
      expect(links.map(&:text)).to eq(%w[الزكاة الصلاة])
      expect(links.first["href"]).to eq("#{fatwas_path}?#{{ topics: [ "الزكاة" ] }.to_query}")
    end
  end

  it "escapes the query everywhere it is shown" do
    query = %(<script>alert(1)</script>)
    result = build_mixed_search_result(hits: [ fatwa_hit("x") ])
    result.relaxed = true
    stub_mixed(query => result)

    get root_path, params: { q: query }

    expect(response.body).not_to include("<script>alert(1)</script>")
    expect(page_html.at_css("h1").text).to include(query)
    expect(page_html.at_css("title").text).not_to include("<script")
  end

  it "names the query and the section on a listing page" do
    stub_search = instance_double(TypesenseSearch::CollectionSearchService, call: build_search_result(hits_by_type: { fatwas: [ fatwa_hit("حكم الصلاة") ] }, total: 1))
    allow(TypesenseSearch::CollectionSearchService).to receive(:new).and_return(stub_search)

    get fatwas_path, params: { q: "الصلاة" }

    expect(page_html.at_css("h1").text.squish).to eq("نتائج البحث عن «الصلاة» في #{I18n.t('navigation.fatwas')} (1)")
  end

  it "links to a scholar's own site when the query is the scholar's name" do
    site = create(:domain, host: "binbaz.example.com")
    create(:scholar, full_name: "عبد العزيز بن عبد الله بن باز", full_name_alias: "ابن باز", published: true, site_domain: site)
    stub_mixed({})

    get root_path, params: { q: "ابن باز" }

    link = page_html.at_css("[data-search-scholar-match] a")
    expect(link["href"]).to eq("http://binbaz.example.com/")
  end

  it "links to the scholar's page here when the scholar has no site of their own" do
    scholar = create(:scholar, full_name: "محمد ناصر الدين الألباني", full_name_alias: "الألباني", published: true)
    stub_mixed({})

    get root_path, params: { q: "الألباني" }

    expect(page_html.at_css("[data-search-scholar-match] a")["href"]).to eq(scholar_path(scholar))
  end
end
