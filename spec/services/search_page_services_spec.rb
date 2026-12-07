# frozen_string_literal: true

require "rails_helper"

RSpec.describe TypesenseSearch::KeyboardLayout do
  it "maps Latin keys to the Arabic letters on the same keys" do
    expect(described_class.to_arabic("hgwghm")).to eq("الصلاة")
    expect(described_class.to_arabic("hgjhvdo")).to eq("التاريخ")
  end

  it "leaves Arabic queries alone" do
    expect(described_class.to_arabic("الصلاة")).to be_nil
  end
end

RSpec.describe TypesenseSearch::ScholarMatch do
  let!(:ibn_baz) { create(:scholar, full_name: "عبد العزيز بن عبد الله بن باز", full_name_alias: "ابن باز", published: true) }

  before { create(:scholar, full_name: "محمد بن صالح العثيمين", published: true) }

  it "matches every query word against the name or its alias, through the normaliser" do
    expect(described_class.call("ابن باز")).to eq([ ibn_baz ])
    expect(described_class.call("عبد العزيز")).to eq([ ibn_baz ])
  end

  it "ignores queries made only of name particles or other words" do
    expect(described_class.call("ابن")).to be_empty
    expect(described_class.call("الله")).to be_empty
    expect(described_class.call("العزيز")).to be_empty
    expect(described_class.call("ابن باز الصلاة")).to be_empty
  end
end

RSpec.describe TypesenseSearch::SearchHit do
  it "shows the whole highlighted title rather than Typesense's fragment" do
    hit = described_class.new({ "document" => { "title" => "سؤال طويل جدا" },
                                "highlights" => [ { "field" => "title", "snippet" => "جدا", "value" => "سؤال طويل <mark>جدا</mark>" } ] }, "fatwa")

    expect(hit.highlighted_title).to eq("سؤال طويل <mark>جدا</mark>")
  end
end
