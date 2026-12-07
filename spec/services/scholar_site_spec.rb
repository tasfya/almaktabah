require "rails_helper"

RSpec.describe ScholarSite do
  let(:site_domain) { create(:domain) }
  let(:scholar) { create(:scholar) }
  let(:other) { create(:scholar) }

  # Records exist before the scholar is linked, as on production, so the
  # site holds only what the spec assigns.
  let!(:own_lecture) { create(:lecture, scholar: scholar, published: true) }
  let!(:own_fatwa) { create(:fatwa, scholar: scholar, published: true) }
  let!(:own_series) { create(:series, scholar: scholar, published: true) }
  let!(:own_lesson) { create(:lesson, series: own_series, published: true) }
  let!(:other_lecture) { create(:lecture, scholar: other, published: true) }
  let!(:other_series) { create(:series, scholar: other, published: true) }

  def site = described_class.new(site_domain)

  before do
    [ own_lecture, other_lecture, other_series ].each { |record| record.assign_to(site_domain) }
    scholar.update!(site_domain: site_domain)
  end

  describe ".all" do
    it "lists domains a scholar names as own site or default domain, never the ilm hub" do
      hub = create(:domain, name: Domain::ILM_NAME)
      create(:scholar, default_domain: hub)
      binramzan = create(:domain)
      create(:scholar, default_domain: binramzan)
      unnamed = create(:domain, name: nil)
      create(:scholar, site_domain: unnamed)

      expect(described_class.all.map(&:domain)).to contain_exactly(site_domain, binramzan, unnamed)
    end
  end

  describe "#plan" do
    it "adds the scholar's missing records, lessons included, and removes other scholars' records" do
      plan = site.plan

      expect(plan["Fatwa"]).to eq(add: [ own_fatwa.id ], remove: [])
      expect(plan["Series"]).to eq(add: [ own_series.id ], remove: [ other_series.id ])
      expect(plan["Lesson"][:add]).to eq([ own_lesson.id ])
      expect(plan["Lecture"]).to eq(add: [], remove: [ other_lecture.id ])
    end

    it "removes rows whose record no longer exists" do
      DomainAssignment.insert({ domain_id: site_domain.id, assignable_type: "Lecture", assignable_id: 999_999 })

      expect(site.plan["Lecture"][:remove]).to include(999_999)
    end

    it "keeps another author's book and lesson that a program on the site uses" do
      matn = create(:book, scholar: other)
      program = create(:program)
      program.assign_to(site_domain)
      create(:program_item, :book, program: program, book: matn)
      other_lesson = create(:lesson, series: other_series)
      create(:program_item, :lesson, program: program, lesson: other_lesson)
      [ matn, other_lesson ].each { |record| record.assign_to(site_domain) }

      plan = site.plan
      expect(plan["Book"][:remove]).not_to include(matn.id)
      expect(plan["Lesson"][:remove]).not_to include(other_lesson.id)
      expect(plan["Series"][:remove]).not_to include(other_series.id)
    end
  end

  describe "#apply! and #problems" do
    it "reports the mismatch, then none once the plan is applied" do
      expect(site.problems).to contain_exactly(
        "2 records by other scholars are assigned",
        "3 published records of its scholars are not assigned"
      )

      site.apply!(site.plan)

      expect(site_domain.domain_assignments.pluck(:assignable_type, :assignable_id)).to contain_exactly(
        [ "Lecture", own_lecture.id ], [ "Fatwa", own_fatwa.id ], [ "Series", own_series.id ], [ "Lesson", own_lesson.id ]
      )
      expect(site.problems).to be_empty
      expect(site.published_counts).to include("Lecture" => 1, "Fatwa" => 1, "Series" => 1, "Lesson" => 1)
    end

    it "reports a site with nothing published" do
      site.apply!(site.plan)
      [ own_lecture, own_fatwa, own_series ].each { |record| record.update_columns(published: false) }

      expect(site.problems).to eq([ "no published records" ])
    end

    it "reports other scholars and an empty listing in search" do
      site.apply!(site.plan)

      expect(site.problems(indexed_scholar_counts: { scholar.id => 3, other.id => 1 }))
        .to eq([ "search lists scholars #{other.id}" ])
      expect(site.problems(indexed_scholar_counts: {})).to eq([ "search lists nothing" ])
    end
  end
end
