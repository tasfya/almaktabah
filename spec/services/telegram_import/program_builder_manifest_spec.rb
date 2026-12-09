require "rails_helper"

# Builds the program from the committed manifest, with plain library records
# standing in for the imported ones, to pin the real program's shape.
RSpec.shared_context "a committed manifest built into a program" do |path|
  let(:manifest) { JSON.parse(Rails.root.join(path).read) }
  let(:source) { manifest["source"] }
  let(:lesson_keys) { {} }

  before do
    scholar = create(:scholar)
    manifest["texts"].each do |text|
      series = Series.create!(scholar: scholar, title: "series #{text['key']}", published: false)
      text["lessons"].each do |lesson|
        record = Lesson.create!(series: series, title: lesson["title"], position: lesson["n"])
        lesson_keys[record.id] = "#{text['key']} #{lesson['n']}"
        TelegramImportRecord.create!(source: source, external_id: "message:#{lesson['message_id']}", record: record, outcome: "created")
      end
      [ text["matn"], *text["transcripts"] ].compact.each do |book|
        record = Book.create!(title: book["title"], scholar: scholar)
        TelegramImportRecord.create!(source: source, external_id: "message:#{book['message_id']}", record: record, outcome: "created")
      end
    end
  end

  def build = TelegramImport::ProgramBuilder.new(manifest: manifest, dry_run: false, io: StringIO.new).call
  def program = TelegramImportRecord.lookup(source, "program")
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed manifest" do
  include_context "a committed manifest built into a program", "data/imports/mtoon_altawheed/manifest.json"

  it "creates 281 items, 55 of them hidden transcripts, 14 exams and one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 14, "ProgramItem" => 281, "CohortSlot" => 281)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 201, "book" => 66, "exam" => 14)
    expect(program.program_items.where(hidden: true).count).to eq(55)
  end

  it "places each exam right after the last lesson it covers" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([
      "usul_sitta 3", "thalatha_usul 17", "tawhid 20", "tawhid 40", "tawhid 54", "kashf 11", "nawaqid 11",
      "masail 11", "fadl_islam 19", "usul_iman 16", "usul_iman 30", "kabair 14", "kabair 30", "kabair 41"
    ])
  end

  it "dates التوحيد 54 on 2026-04-26 and starts the cohort on 2025-11-08" do
    build
    cohort = TelegramImportRecord.lookup(source, "cohort:1447-1448")
    tawhid_54 = lesson_keys.key("tawhid 54")

    expect(cohort.starts_on).to eq(Date.new(2025, 11, 8))
    expect(cohort.cohort_slots.joins(:program_item).find_by(program_items: { lesson_id: tawhid_54 }).available_on)
      .to eq(Date.new(2026, 4, 26))
  end

  it "names each matn item by its text's short title, and leaves the transcripts as their books" do
    build

    matn_titles = program.program_items.book.where(hidden: false).order(:position).map(&:display_title)
    expect(matn_titles).to eq(manifest["texts"].map { _1["title"] })
    expect(matn_titles).to include("واجبنا نحو ما أمرنا الله به", "كتاب الكبائر")
    expect(program.program_items.where(hidden: true).where.not(title_override: nil)).to be_empty
  end

  it "refuses to build when existing items are not a prefix of the program order" do
    build
    TelegramImportRecord.find_by(source: source, external_id: "item:exam:1").destroy!

    expect { build }.to raise_error(TelegramImport::PreflightError, /not a prefix of the program order/)
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed الأشبال manifest" do
  include_context "a committed manifest built into a program", "data/imports/alashbal/manifest.json"

  it "creates 77 lessons, 4 matn, 24 hidden transcripts and 7 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 7, "ProgramItem" => 112, "CohortSlot" => 112)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 77, "book" => 28, "exam" => 7)
    expect(program.program_items.where(hidden: true).count).to eq(24)
    expect(program.program_items.book.where(hidden: false).order(:position).map(&:display_title))
      .to eq([ "منظومة منهج الحق", "الأصول الثلاثة", "كفاية المتعبد وتحفة المتزهد", "الأرجوزة الميئية" ])
  end

  it "places each exam right after the last lesson it covers, and leaves the Fatiha lessons without a matn" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "manhaj 6", "usul 12", "usul 24", "usul 34", "kifaya 12", "kifaya 24", "urjuza 10" ])
    fatiha = items.select { |item| item.lesson? && lesson_keys[item.lesson_id].start_with?("fatiha") }
    expect(fatiha.size).to eq(3)
    expect(fatiha.map(&:matn_item)).to all(be_nil)
    expect(items.select(&:lesson?).reject { fatiha.include?(_1) }.map(&:matn_item)).to all(be_present)
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed الفقه manifest" do
  include_context "a committed manifest built into a program", "data/imports/fiqhalbadr/manifest.json"

  it "creates 80 lessons, 5 matn, 25 hidden transcripts and 6 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 6, "ProgramItem" => 116, "CohortSlot" => 116)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 80, "book" => 30, "exam" => 6)
    expect(program.program_items.where(hidden: true).count).to eq(25)
  end

  it "places each exam right after the last lesson it covers, the last one covering three texts" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "durus 12", "manhaj 15", "manhaj 30", "manhaj 45", "manhaj 56", "asbab 6" ])
    expect(program.exams.order(:id).last.title).to include("أربع قواعد", "رسالة لطيفة", "الأسباب والأعمال")
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed فقه الصلاة manifest" do
  include_context "a committed manifest built into a program", "data/imports/fiqhalsalah/manifest.json"

  it "creates 68 lessons, 4 matn, 21 hidden transcripts and 6 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 6, "ProgramItem" => 99, "CohortSlot" => 99)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 68, "book" => 25, "exam" => 6)
    expect(program.program_items.where(hidden: true).count).to eq(21)
  end

  it "places each exam right after the last lesson it covers, the first one covering two texts" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "manhaj 8", "manhaj 20", "umda 12", "umda 24", "umda 38", "taazim 6" ])
    expect(program.exams.order(:id).first.title).to include("أذكار الطهارة والصلاة", "منهج السالكين")
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed العقيدة المستوى الخامس manifest" do
  include_context "a committed manifest built into a program", "data/imports/aqeedaa5/manifest.json"

  it "creates 390 lessons, 2 matn, 78 hidden transcripts and 19 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 19, "ProgramItem" => 489, "CohortSlot" => 489)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 390, "book" => 80, "exam" => 19)
    expect(program.program_items.where(hidden: true).count).to eq(78)
  end

  it "places each exam right after the last lesson it covers" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "fath 20", "fath 40", "fath 60", "fath 85", "fath 110" ] + (20..280).step(20).map { "maarij #{_1}" })
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed العقيدة المستوى الرابع manifest" do
  include_context "a committed manifest built into a program", "data/imports/mton_aqeda4/manifest.json"

  it "creates 167 lessons, 5 matn, 42 hidden transcripts and 9 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 9, "ProgramItem" => 223, "CohortSlot" => 223)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 167, "book" => 47, "exam" => 9)
    expect(program.program_items.where(hidden: true).count).to eq(42)
  end

  it "places each exam right after the last lesson it covers, the first two covering two texts each" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "tathir 11", "iman 7", "sharia 21", "sharia 41", "sharia 61", "sharia 81", "sharia 101", "sharia 121",
                          "sharia 140" ])
    expect(program.exams.order(:id).first(2).map(&:title)).to eq([ "اختبار لمعة الاعتقاد الهادي إلى سبيل الرشاد، تطهير الاعتقاد من أدران الإلحاد",
                                                                  "اختبار أصول السنة، كتاب الإيمان" ])
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed العقيدة المستوى الثالث manifest" do
  include_context "a committed manifest built into a program", "data/imports/mton_aqeda3/manifest.json"

  it "creates 187 lessons, 9 matn, 47 hidden transcripts and 12 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 12, "ProgramItem" => 255, "CohortSlot" => 255)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 187, "book" => 56, "exam" => 12)
    expect(program.program_items.where(hidden: true).count).to eq(47)
  end

  it "places each exam right after the last lesson it covers, the first one covering two texts" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "madkhal 4", "tabukiya 11", "maqdisi 22", "sullam 12", "iman 12", "tajrid 14",
                          "nuut 14", "nuut 27", "ubudiya 20", "hamawiya 19", "hamawiya 37", "tahawiya 22" ])
    expect(program.exams.order(:id).first.title).to include("مقدمات في دراسة التوحيد", "مدخل لدراسات العقيدة")
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed الآداب والأخلاق manifest" do
  include_context "a committed manifest built into a program", "data/imports/adab_akhlaq/manifest.json"

  it "creates 198 lessons, 6 matn, 46 hidden transcripts and 11 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 11, "ProgramItem" => 261, "CohortSlot" => 261)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 198, "book" => 52, "exam" => 11)
    expect(program.program_items.where(hidden: true).count).to eq(46)
  end

  it "places each exam right after the last lesson it covers, the first one covering three texts" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "ilbiri 3", "mimiya 11", "hamalat 18" ] + (20..140).step(20).map { "adab #{_1}" } + [ "adab 162" ])
    expect(program.exams.order(:id).first.title).to include("حسن الخلق", "عنوان الحكم", "الإلبيري")
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed التفسير وعلوم القرآن manifest" do
  include_context "a committed manifest built into a program", "data/imports/tafser7/manifest.json"

  it "creates 198 lessons, 6 matn, 42 hidden transcripts and 12 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 12, "ProgramItem" => 258, "CohortSlot" => 258)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 198, "book" => 48, "exam" => 12)
    expect(program.program_items.where(hidden: true).count).to eq(42)
  end

  it "places each exam right after the last lesson it covers" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "fadail 11", "usul 10", "qawaid 17", "qawaid 31", "fatiha 12", "kursi 14", "kursi 27",
                          "ayat 20", "ayat 40", "ayat 60", "ayat 80", "ayat 101" ])
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed العقيدة المستوى الثاني manifest" do
  include_context "a committed manifest built into a program", "data/imports/mtoon_aqeeda/manifest.json"

  it "creates 188 lessons, 20 matn, 47 hidden transcripts and 12 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 12, "ProgramItem" => 267, "CohortSlot" => 267)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 188, "book" => 67, "exam" => 12)
    expect(program.program_items.where(hidden: true).count).to eq(47)
  end

  it "places each exam right after the last lesson it covers, الواسطية in three parts" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([
      "itiqad 1", "qayrawani 5", "usul 14", "muzani 8", "qalb 4", "shajara 19",
      "wasitiya 16", "wasitiya 32", "wasitiya 50", "sarih 4", "muthla 16", "adilla 12"
    ])
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed أحاديث الأحكام manifest" do
  include_context "a committed manifest built into a program", "data/imports/ahadeethahkam/manifest.json"

  it "creates 134 lessons, 3 matn, 38 hidden transcripts and 11 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 11, "ProgramItem" => 186, "CohortSlot" => 186)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 134, "book" => 41, "exam" => 11)
    expect(program.program_items.where(hidden: true).count).to eq(38)
  end

  it "places each exam right after the last lesson it covers" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "kifaya 12", "kifaya 24", "arbaeen 9", "arbaeen 18", "arbaeen 27", "arbaeen 36",
                          "umda 15", "umda 30", "umda 45", "umda 60", "umda 74" ])
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed أحاديث الأحكام المستوى الثاني manifest" do
  include_context "a committed manifest built into a program", "data/imports/ahadeethahkam2/manifest.json"

  it "creates 101 lessons, 5 matn, 34 hidden transcripts and 8 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 8, "ProgramItem" => 148, "CohortSlot" => 148)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 101, "book" => 39, "exam" => 8)
    expect(program.program_items.where(hidden: true).count).to eq(34)
  end

  it "places each exam right after the last lesson it covers, and leaves the two hadith texts without a matn" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "darda 3", "jawami 12", "jawami 23", "kabair 13", "kabair 24", "qatl 10", "arbaun 18", "arbaun 38" ])
    expect(program.exams.order(:id).first.title).to include("احرص", "يرد الله", "أبي الدرداء")
    hadith = items.select { |item| item.lesson? && lesson_keys[item.lesson_id].start_with?("ihris", "yurid") }
    expect(hadith.size).to eq(3)
    expect(hadith.map(&:matn_item)).to all(be_nil)
    expect(items.select(&:lesson?).reject { hadith.include?(_1) }.map(&:matn_item)).to all(be_present)
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed أعمال القلوب manifest" do
  include_context "a committed manifest built into a program", "data/imports/aemal_alqulub/manifest.json"

  it "creates 151 lessons, 5 matn, 51 hidden transcripts and 9 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 9, "ProgramItem" => 216, "CohortSlot" => 216)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 151, "book" => 56, "exam" => 9)
    expect(program.program_items.where(hidden: true).count).to eq(51)
  end

  it "places each exam right after the last lesson it covers, the first ones covering two texts each" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "adab 4", "risala 13", "ahadith 18", "ahadith 38", "daa 16", "daa 34", "daa 52", "daa 67", "daa 83" ])
    expect(program.exams.order(:id).first(2).map(&:title)).to match([ include("منظومة السير", "أدب النفوس"), include("الهائية", "إخوانه") ])
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed الأدعية والأذكار manifest" do
  include_context "a committed manifest built into a program", "data/imports/adeiat_adhkar/manifest.json"

  it "creates 164 lessons, 4 matn, 56 hidden transcripts and 10 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 10, "ProgramItem" => 234, "CohortSlot" => 234)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 164, "book" => 60, "exam" => 10)
    expect(program.program_items.where(hidden: true).count).to eq(56)
  end

  it "places each exam right after the last lesson it covers, the first one covering the مجلس and تحفة الأخيار" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "tuhfa 20", "wabil 18", "wabil 36", "wabil 51", "kalim 18", "kalim 33", "kalim 48",
                          "dhikr 15", "dhikr 30", "dhikr 44" ])
    expect(program.exams.order(:id).first.title).to include("مجلس في فوائد الذكر", "تحفة الأخيار")
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed السيرة النبوية manifest" do
  include_context "a committed manifest built into a program", "data/imports/alsseerah/manifest.json"

  it "creates 100 lessons, 3 matn, 19 hidden transcripts and 8 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 8, "ProgramItem" => 130, "CohortSlot" => 130)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 100, "book" => 22, "exam" => 8)
    expect(program.program_items.where(hidden: true).count).to eq(19)
    expect(program.program_items.book.where(hidden: false).order(:position).map(&:display_title))
      .to eq([ "الأرجوزة الميئية", "الفصول في سيرة الرسول ﷺ", "شمائل النبي ﷺ" ])
  end

  it "places each exam right after the last lesson it covers" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "urjuza 5", "fusul 12", "fusul 24", "fusul 36", "fusul 50", "shamail 15", "shamail 30", "shamail 45" ])
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed فقه الصيام manifest" do
  include_context "a committed manifest built into a program", "data/imports/fiqhalsiyam/manifest.json"

  it "creates 25 lessons, 2 matn, 7 hidden transcripts and 2 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 2, "ProgramItem" => 36, "CohortSlot" => 36)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 25, "book" => 9, "exam" => 2)
    expect(program.program_items.where(hidden: true).count).to eq(7)
  end

  it "builds its own program beside the فقه الصلاة program of the same channel" do
    salah = Program.create!(title: "برنامج فقه الصلاة", published: false)
    TelegramImportRecord.create!(source: "t.me/fiqhalhajj", external_id: "program", record: salah, outcome: "created")

    expect(build.created).to include("Program" => 1)
    expect(program).not_to eq(salah)
    expect(salah.reload.program_items).to be_empty
  end

  it "places each exam right after the last lesson it covers" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "umda 5", "muslim 12" ])
  end
end

RSpec.describe TelegramImport::ProgramBuilder, "with the committed فقه الحج manifest" do
  include_context "a committed manifest built into a program", "data/imports/fiqhalhajj/manifest.json"

  it "creates 29 lessons, 5 matn, 4 hidden transcripts and 3 exams, one slot per item" do
    report = build

    expect(report.created).to eq("Program" => 1, "Cohort" => 1, "Exam" => 3, "ProgramItem" => 41, "CohortSlot" => 41)
    expect(program.program_items.group(:kind).count).to eq("lesson" => 29, "book" => 9, "exam" => 3)
    expect(program.program_items.where(hidden: true).count).to eq(4)
  end

  it "places each exam right after the last lesson it covers, the last one after فضائل يوم عرفة" do
    build

    items = program.program_items.to_a
    after = items.each_with_index.select { |item, _| item.exam? }.map do |_, index|
      items[0...index].reverse.find(&:lesson?).then { lesson_keys[_1.lesson_id] }
    end
    expect(after).to eq([ "maqasid 7", "tahqiq 8", "arafa 1" ])
  end
end
