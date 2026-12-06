require "rails_helper"

RSpec.describe DomainAssignable do
  let!(:global_default) { create(:domain, is_default: true) }
  let(:scholar_site) { create(:domain) }
  let(:scholar) { create(:scholar, default_domain: scholar_site) }

  {
    lesson: -> { { series: create(:series, scholar: scholar) } },
    series: -> { { scholar: scholar } },
    book: -> { { scholar: scholar } },
    article: -> { { scholar: scholar } },
    lecture: -> { { scholar: scholar } },
    fatwa: -> { { scholar: scholar } },
    news: -> { { scholar: scholar } }
  }.each do |factory, attributes|
    it "assigns a #{factory} to its scholar's default domain and the global default" do
      record = build(factory, **instance_exec(&attributes))
      record.save!
      expect(record.reload.domains).to include(scholar_site, global_default)
    end
  end

  it "also assigns new content to the scholar's own site, without making it the default domain" do
    own_site = create(:domain)
    scholar.update!(site_domain: own_site)

    lesson = create(:lesson, series: create(:series, scholar: scholar))

    expect(lesson.reload.domains).to include(scholar_site, own_site, global_default)
    expect(scholar.reload.default_domain).to eq(scholar_site)
  end

  it "assigns to the own site alone when the scholar has no default domain" do
    own_site = create(:domain)
    scholar.update!(default_domain: nil, site_domain: own_site)

    fatwa = build(:fatwa, scholar: scholar)
    fatwa.save!

    expect(fatwa.reload.domains).to include(own_site)
    expect(fatwa.domains).not_to include(scholar_site)
  end

  it "assigns a model without a scholar to the global default only" do
    expect(create(:program).domains).to eq([ global_default ])
  end
end
