require "rails_helper"

RSpec.describe "Search results page", :typesense, type: :system, js: true do
  let!(:domain) { create(:domain, host: "127.0.0.1") }
  let(:scholar) { create(:scholar, full_name: "عبد العزيز بن باز") }

  it "names the query, and shows the whole title with the matched word marked" do
    title = "إذا أردت أن أعمل بعمل معين ولكن اشترط علي حلق اللحية ماذا أعمل؟ لا طاعة لمخلوق في معصية الخالق"
    fatwa = create(:fatwa, title: title, question: title, scholar: scholar, audio: nil, video: nil)
    fatwa.update!(domains: [ domain ])
    index_records(fatwa)

    visit root_path(q: "الخالق")

    expect(page).to have_css("h1", text: "نتائج البحث عن «الخالق»")
    expect(page).to have_css("nav.breadcrumbs", text: "نتائج البحث")
    expect(page).to have_css(".card-title", text: title)
    expect(page).to have_css(".card-title mark", text: "الخالق")
  end

  it "suggests the Arabic letters of a query typed on an English keyboard, and the site's topics" do
    fatwa = create(:fatwa, title: "فضل الصلاة", category: "الصلاة", scholar: scholar, audio: nil, video: nil)
    fatwa.update!(domains: [ domain ])
    index_records(fatwa)

    visit root_path(q: "hgwghm")

    expect(page).to have_content(I18n.t("search.index.no_results_title"))
    within("[data-search-did-you-mean]") { click_link "الصلاة" }
    expect(page).to have_css("h1", text: "نتائج البحث عن «الصلاة»")
    expect(page).to have_content("فضل الصلاة")
  end

  it "lists the site's popular topics when nothing matches" do
    %w[فضل\ الصيام زكاة\ الفطر].each do |title|
      create(:fatwa, title: title, category: "الصيام", scholar: scholar, audio: nil, video: nil).update!(domains: [ domain ])
    end

    visit root_path(q: "prayer")

    within("[data-search-popular-topics]") { expect(page).to have_link("الصيام") }
  end
end
