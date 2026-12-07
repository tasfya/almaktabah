# frozen_string_literal: true

require "rails_helper"

RSpec.describe TypesenseSearch::ArabicText do
  describe ".normalize" do
    it "unifies alef forms, ta marbuta and alef maqsura, and drops tashkeel and tatweel" do
      expect(described_class.normalize("أإآٱ ة ى")).to eq("اااا ه ي")
      expect(described_class.normalize("بِسْمِ اللَّهِ")).to eq("بسم الله")
      expect(described_class.normalize("العـــلم")).to eq("العلم")
    end
  end

  describe ".stem_word" do
    it "strips the article and the particles fused to it" do
      %w[الصلاة صلاة والصلاة فالصلاة بالصلاة كالصلاة للصلاة الصلاه].each do |word|
        expect(described_class.stem_word(word)).to eq("صلاه"), word
      end
    end

    it "keeps a lone leading letter that may belong to the root" do
      expect(described_class.stem_word("وسائل")).to eq("وسائل")
      expect(described_class.stem_word("بخاري")).to eq("بخاري")
      expect(described_class.stem_word("البخاري")).to eq("بخاري")
    end

    it "keeps short words whole" do
      expect(described_class.stem_word("الم")).to eq("الم")
    end

    it "keeps words that only look like they carry the article" do
      %w[اللهم الآن الذي الذين].each do |word|
        expect(described_class.stem_word(word)).to eq(described_class.normalize(word)), word
      end
    end

    it "needs three letters left after a fused particle" do
      expect(described_class.stem_word("بالغه")).to eq("بالغه")
      expect(described_class.stem_word("الحج")).to eq("حج")
    end

    it "brings the forms of the divine name together" do
      expect(%w[الله لله والله بالله].map { |w| described_class.stem_word(w) }.uniq).to eq([ "الله" ])
    end
  end

  describe ".stem" do
    it "keeps one stem per word, in order, without punctuation" do
      expect(described_class.stem("قال: تجشّم عناءَ السفر.")).to eq("قال تجشم عناء سفر")
    end
  end
end

RSpec.describe TypesenseSearch::Highlighter do
  it "marks the matched words of the original text, keeping its spelling" do
    expect(described_class.new("الصلاه").mark("فضلُ صلاةِ الجماعة")).to eq("فضلُ <mark>صلاةِ</mark> الجماعة")
  end

  it "escapes the text" do
    expect(described_class.new("علم").mark("<b>علم</b>")).to eq("&lt;b&gt;<mark>علم</mark>&lt;/b&gt;")
  end

  it "prefix-matches the last word as Typesense does" do
    expect(described_class.new("التوح").match?("كتاب التوحيد")).to be(true)
    expect(described_class.new("التوح ").match?("كتاب التوحيد")).to be(false)
  end

  it "cuts a window around the first match" do
    text = ([ "كلمة" ] * 40 + [ "السفر" ] + [ "كلمة" ] * 40).join(" ")
    snippet = described_class.new("سفر").snippet(text, before: 2, after: 2)

    expect(snippet).to eq("… كلمة كلمة <mark>السفر</mark> كلمة كلمة …")
  end

  it "returns no snippet without a match" do
    expect(described_class.new("سفر").snippet("لا شيء هنا")).to be_nil
  end
end
