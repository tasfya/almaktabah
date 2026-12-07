require "rails_helper"

RSpec.describe SeriesDuplicateReport do
  let(:scholar) { create(:scholar) }

  def series_with(title, durations, scholar: self.scholar)
    create(:series, title: title, scholar: scholar).tap do |series|
      durations.each_with_index { |duration, i| create(:lesson, series: series, duration: duration, position: i + 1) }
    end
  end

  def report
    out = StringIO.new
    described_class.new(out: out).call
    out.string
  end

  def section(text, heading)
    text[/### #{Regexp.escape(heading)}.*?(?=^###|^## |\z)/m].to_s
  end

  it "normalizes Arabic spelling and drops digits and punctuation" do
    expect(described_class.normalize("شرحُ كتابِ التوحيد2 - الآخرة")).to eq(%w[شرح كتاب التوحيد الاخره])
  end

  it "lists series sharing recordings or a title as likely duplicates, with links and lesson counts" do
    twin_a = series_with("شرح كتاب التوحيد2", [ 710, 2566, 1023, 2054 ])
    twin_b = series_with("شرح كتاب التوحيد الذي حق الله على العبيد", [ 711, 2566, 1023, 2054 ])
    series_with("شرح القواعد الأربع", [ 300 ])
    series_with("القواعد الأربع", [ 900 ])

    likely = section(report, "Likely duplicates")

    expect(likely).to include("«#{twin_a.title}» — #{scholar.name}, 4 lessons — [##{twin_a.id}](https://localhost/")
    expect(likely).to include("[##{twin_b.id}]")
    expect(likely).to include("one title contains the other; same lesson count (4); 4 lessons (100% of the smaller series)")
    expect(likely).to include("«القواعد الأربع»").and include("why: same title")
  end

  it "keeps loosely related titles apart, and ignores two lessons of equal length" do
    series_with("شرح عمدة الأحكام", [ 400 ])
    series_with("شرح كتاب التوحيد وكتاب عمدة الأحكام", [ 500 ])
    series_with("الأصول الثلاثة", [ 100, 200, 300 ])
    series_with("فضل الإسلام", [ 100, 200, 999 ])

    text = report

    expect(section(text, "Likely duplicates")).not_to include("«")
    expect(section(text, "Possible duplicates")).to include("«شرح عمدة الأحكام»")
    expect(text).not_to include("«فضل الإسلام»")
  end

  it "keeps a small series whose lengths happen to match a big one among the possible duplicates" do
    series_with("فضل الإسلام", [ 300, 400, 500 ])
    series_with("شرح صحيح البخاري", (300..330).to_a + [ 400, 500 ])

    text = report

    expect(section(text, "Likely duplicates")).not_to include("«")
    expect(section(text, "Possible duplicates")).to include("«فضل الإسلام»")
  end

  it "pairs only series of the same scholar" do
    series_with("شرح القواعد الأربع", [ 300, 400, 500 ])
    series_with("شرح القواعد الأربع", [ 300, 400, 500 ], scholar: create(:scholar))

    expect(section(report, "Likely duplicates (0)")).to be_present
  end

  it "flags vague titles" do
    series_with("الدروس", [ 300 ])
    series_with("مترجم", [ 300 ])
    series_with("شرح الأصول الستة", [ 300 ])

    vague = section(report, "Vague titles")

    expect(vague).to include("«الدروس»").and include("«مترجم»")
    expect(vague).not_to include("الأصول الستة")
  end
end
