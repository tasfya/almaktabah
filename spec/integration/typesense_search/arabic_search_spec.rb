# frozen_string_literal: true

require "rails_helper"

# Regression specs for Arabic search: spelling variants (#783), ranking (#785)
# and transcripts (#786), against a real Typesense with the current schema.
RSpec.describe "Arabic search", :typesense do
  let(:scholar) { create(:scholar, full_name: "Ibn Baz") }

  def lecture(title, content: nil, transcript: nil)
    json = transcript && { segments: [ { start: 0, end: 5, text: transcript } ] }.to_json
    create(:lecture, title: title, description: nil, content: content, transcription_json: json,
                     audio: nil, video: nil, thumbnail: nil, scholar: scholar)
  end

  def fatwa(title, answer: "جواب", transcript: nil)
    json = transcript && { segments: [ { start: 0, end: 5, text: transcript } ] }.to_json
    create(:fatwa, title: title, question: title, answer: answer, transcription_json: json,
                   audio: nil, video: nil, scholar: scholar)
  end

  def search(query)
    TypesenseSearch::MixedSearchService.new(query: query).call.grouped_hits[:mixed]
  end

  def titles(query) = search(query).map(&:title)

  it "searches the stem fields of the current schema" do
    expect(TypesenseSearch::Schema.current?).to be(true)
  end

  describe "ابن and بن as one word" do
    let(:bin_baz) { create(:scholar, full_name: "عبد العزيز بن باز") }
    let(:ibn_uthaymin) { create(:scholar, full_name: "ابن عثيمين") }

    before do
      index_records(
        create(:fatwa, title: "حكم صلاة الوتر", question: "س", answer: "ج", audio: nil, video: nil, scholar: bin_baz),
        create(:fatwa, title: "حكم صيام الست", question: "س", answer: "ج", audio: nil, video: nil, scholar: ibn_uthaymin)
      )
    end

    it "finds بن باز for ابن باز and ابن عثيمين for بن عثيمين, in the strict pass" do
      result = TypesenseSearch::MixedSearchService.new(query: "ابن باز").call
      expect(result).not_to be_relaxed
      expect(result.grouped_hits[:mixed].map(&:title)).to eq([ "حكم صلاة الوتر" ])

      result = TypesenseSearch::MixedSearchService.new(query: "بن عثيمين").call
      expect(result).not_to be_relaxed
      expect(result.grouped_hits[:mixed].map(&:title)).to eq([ "حكم صيام الست" ])
    end

    it "puts the synonyms on collections a rebuild creates" do
      names = TypesenseSearch::Rebuild.new(out: StringIO.new).build
      names.each do |name|
        synonyms = Array(TypesenseSearch::Client.instance.collections[name].synonyms.retrieve["synonyms"])
        expect(synonyms.map { |s| [ s["id"], s["synonyms"] ] }).to include([ "ibn", %w[ابن بن] ]), name
      end
    ensure
      names&.each { |name| TypesenseSearch::Client.instance.collections[name].delete }
    end
  end

  describe "spelling variants (#783)" do
    before do
      index_records(
        lecture("الصلاة"),
        lecture("فضل صلاة الجماعة"),
        lecture("والصلاة على النبي"),
        lecture("أحكام الصيام"),
        lecture("الصيام في رمضان"),
        fatwa("شرح الأسماء الحسنى"),
        fatwa("بِسْمِ اللَّهِ الرَّحْمٰنِ الرَّحِيمِ")
      )
    end

    it "returns the same results for الصلاة, صلاة, والصلاة and الصلاه" do
      expected = titles("الصلاة")

      expect(expected).to contain_exactly("الصلاة", "فضل صلاة الجماعة", "والصلاة على النبي")
      %w[صلاة والصلاة الصلاه].each do |variant|
        expect(titles(variant)).to match_array(expected), "#{variant} should match like الصلاة"
      end
    end

    it "never ranks fasting first for الصلاه" do
      expect(titles("الصلاه")).not_to include(a_string_including("الصيام"))
    end

    it "treats أ/ا, ى/ي and tashkeel as the same letters" do
      expect(titles("الاسماء")).to eq(titles("الأسماء"))
      expect(titles("الاسماء")).to eq([ "شرح الأسماء الحسنى" ])
      expect(titles("بسم الله")).to eq([ "بِسْمِ اللَّهِ الرَّحْمٰنِ الرَّحِيمِ" ])
    end

    it "highlights the matched variant inside the full title" do
      hit = search("الصلاه").find { |h| h.title == "فضل صلاة الجماعة" }

      expect(hit.highlighted_title).to eq("فضل <mark>صلاة</mark> الجماعة")
    end

    it "falls back to typo matches only when nothing matches exactly" do
      expect(titles("الصيامم")).to include("أحكام الصيام")
      expect(titles("الصيام")).to contain_exactly("أحكام الصيام", "الصيام في رمضان")
    end
  end

  describe "ranking (#785)" do
    it "requires every word of a multi-word query" do
      book = create(:book, title: "الكواشف الجلية عن معاني الواسطية", description: nil, scholar: scholar)
      index_records(book, lecture("الرقية الشرعية"), lecture("الخلقة"), lecture("الكواشف"))

      expect(titles("الكواشف الجلية")).to eq([ book.title ])
    end

    it "ranks an exact phrase above the same words apart" do
      index_records(
        lecture("سفر", content: "تجشم الطالب في طلب العلم كل عناء ثم السفر الطويل"),
        lecture("رحلة", content: "قال تجشم عناء السفر لطلب العلم")
      )

      expect(titles("تجشم عناء السفر")).to eq(%w[رحلة سفر])
    end

    it "puts a series above news that match as well" do
      news = Array.new(3) { |i| create(:news, title: "خبر عن التوحيد #{i}", description: nil, content: "نص الخبر", scholar: scholar) }
      series = create(:series, :with_published_lesson, title: "شرح كتاب التوحيد", description: nil, scholar: scholar)
      index_records(news, series)

      expect(titles("التوحيد").first).to eq("شرح كتاب التوحيد")
    end

    it "mixes types by relevance rather than listing one type first" do
      title_match = fatwa("حكم تارك الصلاة")
      body_match = lecture("خطبة الجمعة", content: "الصلاة عماد الدين")
      index_records(body_match, title_match)

      expect(titles("الصلاة")).to eq([ "حكم تارك الصلاة", "خطبة الجمعة" ])
    end
  end

  describe "transcripts (#786)" do
    let!(:target) { lecture("كيف نحقق التوحيد", transcript: "وكان السلف يتجشمون المشاق، قال: تجشم عناء السفر في طلب الحديث") }

    before { index_records(target, lecture("السفر", content: "آداب السفر")) }

    it "finds a lecture by a phrase only its transcript contains" do
      expect(titles("تجشم عناء السفر")).to eq([ "كيف نحقق التوحيد" ])
    end

    it "shows a highlighted passage of the transcript" do
      hit = search("تجشم عناء السفر").first

      expect(hit.snippet).to include("<mark>تجشم</mark> <mark>عناء</mark> <mark>السفر</mark>")
    end

    it "ranks a title match above a transcript match" do
      expect(titles("السفر")).to eq([ "السفر", "كيف نحقق التوحيد" ])
    end

    it "keeps transcripts out of the stored document" do
      document = TypesenseSearch::Client.instance.collections["Lecture"].documents[target.id.to_s].retrieve

      expect(document.keys).not_to include("transcript_stem", "title_stem", "text_stem")
    end
  end

  describe "fatwa transcripts" do
    let!(:target) { fatwa("حكم صلاة الجماعة", answer: nil, transcript: "ومن ترك الجماعة بغير عذر فقد أساء، والمساجد بيوت الأتقياء") }

    before { index_records(target, fatwa("المساجد")) }

    it "finds a fatwa by a phrase only its transcript contains" do
      expect(titles("بيوت الأتقياء")).to eq([ "حكم صلاة الجماعة" ])
    end

    it "shows a highlighted passage of the transcript" do
      hit = search("بيوت الأتقياء").first

      expect(hit.snippet).to include("<mark>بيوت</mark> <mark>الأتقياء</mark>")
    end

    it "ranks a title match above a transcript match" do
      expect(titles("المساجد")).to eq([ "المساجد", "حكم صلاة الجماعة" ])
    end
  end

  describe "a collection built before the stem fields" do
    before do
      client = TypesenseSearch::Client.instance
      client.collections["Lecture"].delete
      legacy = Lecture.typesense_settings.get_setting(:predefined_fields).reject { |f| f["name"].end_with?("_stem") || f["name"] == "rank_boost" }
      client.collections.create("name" => "Lecture", "fields" => legacy)
      Lecture.instance_variable_set(:@typesense_indexes, {})
      TypesenseSearch::Schema.reset!
      index_records(lecture("الصلاة", transcript: "نص طويل"))
    end

    it "keeps serving the legacy query and hides the stem values written into it" do
      expect(TypesenseSearch::Schema.current?).to be(false)

      hit = search("الصلاة").first
      expect(hit.title).to eq("الصلاة")
      expect(hit.instance_variable_get(:@document).keys).not_to include("transcript_stem")
    end
  end
end
