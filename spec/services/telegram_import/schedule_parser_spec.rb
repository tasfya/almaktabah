require "rails_helper"

RSpec.describe TelegramImport::ScheduleParser do
  let(:config) { YAML.load_file(file_fixture("telegram_import/config.yml")) }
  let(:rows) do
    described_class.new(file_fixture("telegram_import/schedule_sample.txt").read,
                        texts: config["texts"], start_year: 2025).rows
  end
  let(:lessons) { rows.select { _1["kind"] == "lesson" } }
  let(:exams) { rows.select { _1["kind"] == "exam" } }

  it "parses lesson rows despite the PDF's mangled Arabic" do
    expect(lessons.first(2)).to eq([
      { "kind" => "lesson", "text_key" => "wajibuna", "n" => 1, "date" => Date.new(2025, 11, 8) },
      { "kind" => "lesson", "text_key" => "qawaid", "n" => 1, "date" => Date.new(2025, 11, 9) }
    ])
  end

  it "moves to the next year when the month goes down" do
    expect(lessons.last).to include("text_key" => "qawaid", "n" => 4, "date" => Date.new(2026, 1, 3))
  end

  it "takes the year from a date written in full" do
    text = <<~TEXT
      القواعد األربع 1          12/31          6/30        الثالثاء
      القواعد األربع 2          2025/1/1       7/1         األربعاء
      القواعد األربع 3          1/4            7/4         السبت
    TEXT
    rows = described_class.new(text, texts: config["texts"], start_year: 2024).rows

    expect(rows.map { _1.slice("n", "date") }).to eq([
      { "n" => 1, "date" => Date.new(2024, 12, 31) },
      { "n" => 2, "date" => Date.new(2025, 1, 1) },
      { "n" => 3, "date" => Date.new(2025, 1, 4) }
    ])
  end

  it "reads an exam window whose opening date carries the year" do
    text = <<~TEXT
      القواعد األربع 1          12/30              6/29        االثنين
      اختبار القواعد األربع     1/2 – 2025/1/1      7/2 – 7/1    األربعاء إلى الخميس
    TEXT
    rows = described_class.new(text, texts: config["texts"], start_year: 2024).rows

    expect(rows.last).to include("kind" => "exam", "opens_on" => Date.new(2025, 1, 1), "closes_on" => Date.new(2025, 1, 2))
  end

  it "raises on a written year that is not the current or the next one, such as a Hijri date" do
    text = "القواعد األربع 1          1447/7/1         السبت\n"

    expect { described_class.new(text, texts: config["texts"], start_year: 2025).rows }
      .to raise_error(described_class::Error, %r{1447/7/1})
  end

  it "reads a right-to-left exam window as opens → closes and finds every text it covers" do
    expect(exams.first).to include("text_keys" => %w[wajibuna qawaid usul_sitta], "range" => nil,
                                   "opens_on" => Date.new(2025, 11, 19), "closes_on" => Date.new(2025, 11, 21))
  end

  it "parses a Monday→Thursday window and a lesson range" do
    expect(exams.last).to include("text_keys" => %w[usul_sitta], "range" => [ 1, 3 ],
                                  "opens_on" => Date.new(2026, 1, 5), "closes_on" => Date.new(2026, 1, 8))
  end

  it "reads «الاختبار …», which the PDF extracts as «االختبار», as an exam row" do
    text = file_fixture("telegram_import/schedule_sample.txt").read.sub("\u202bاختبار األصول", "\u202bاالختبار األول يف األصول")
    rows = described_class.new(text, texts: config["texts"], start_year: 2025).rows

    expect(rows.last).to include("kind" => "exam", "text_keys" => %w[usul_sitta], "range" => [ 1, 3 ])
  end

  it "keeps breaks in order" do
    expect(rows.map { _1["kind"] }).to eq(%w[lesson] * 7 + %w[exam break lesson exam])
  end

  it "reads an en-dash window, skips a «-» placeholder row and joins an exam title wrapped onto the next lines" do
    text = <<~TEXT
      القواعد األربع 1          1/4           7/4         السبت
           -                    1/5           7/5         األحد
      اختبار (القواعد األربع) و    1/10 – 1/7    7/10 – 7/7    الثالثاء إلى الجمعة
      (األصول الستة) (1-3)

      الأصول الستة 1             1/11          7/11        السبت
      اختبار الأصول الستة         1/14 – 1/12   7/14 – 7/12   الثالثاء إلى الجمعة

      نهاية البرنامج القواعد األربع
    TEXT
    rows = described_class.new(text, texts: config["texts"], start_year: 2026).rows

    expect(rows.map { _1["kind"] }).to eq(%w[lesson exam lesson exam])
    expect(rows[1]).to include("text_keys" => %w[qawaid usul_sitta], "range" => [ 1, 3 ],
                               "opens_on" => Date.new(2026, 1, 7), "closes_on" => Date.new(2026, 1, 10))
    expect(rows[3]).to include("text_keys" => %w[usul_sitta], "range" => nil)
  end

  it "skips a «***» filler row" do
    text = <<~TEXT
      القواعد األربع 1          1/4           7/4         السبت
      ***                       1/5           7/5         األحد
      اختبار القواعد األربع      1/10 – 1/7    7/10 – 7/7    الثالثاء إلى الجمعة
    TEXT
    rows = described_class.new(text, texts: config["texts"], start_year: 2026).rows

    expect(rows.map { _1["kind"] }).to eq(%w[lesson exam])
  end

  it "reads dates, lesson numbers and exam ranges written in Arabic-Indic digits, mixed with Latin ones" do
    text = <<~TEXT
      القواعد األربع ١           ٤/٢٠          ١٠/١١        السبت
      القواعد األربع 5           5 /٤          ١٠/٢5        السبت
      اختبار القواعد األربع (‪)5-١‬    5/١٧-5/١٤    ١١/٩-١١/6    الثالثاء إلى الجمعة
    TEXT
    rows = described_class.new(text, texts: config["texts"], start_year: 2024).rows

    expect(rows.first(2)).to eq([
      { "kind" => "lesson", "text_key" => "qawaid", "n" => 1, "date" => Date.new(2024, 4, 20) },
      { "kind" => "lesson", "text_key" => "qawaid", "n" => 5, "date" => Date.new(2024, 5, 4) }
    ])
    expect(rows.last).to include("kind" => "exam", "text_keys" => %w[qawaid], "range" => [ 1, 5 ],
                                 "opens_on" => Date.new(2024, 5, 14), "closes_on" => Date.new(2024, 5, 17))
  end
end
