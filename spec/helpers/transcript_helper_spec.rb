require "rails_helper"

RSpec.describe TranscriptHelper do
  def segment(text, start, finish)
    { "text" => " #{text}", "start" => start, "end" => finish }
  end

  it "breaks at a pause once a paragraph is long enough, keeping every segment in order" do
    words = Array.new(60) { |i| "كلمة#{i}" * 2 }
    segments = words.each_with_index.map { |w, i| segment(w, i * 2, i * 2 + (i == 30 ? 1 : 2)) }

    paragraphs = helper.transcript_paragraphs("segments" => segments, "text" => "ignored")

    expect(paragraphs.size).to be > 1
    expect(paragraphs.join(" ")).to eq(words.join(" "))
    expect(paragraphs.first.length).to be >= TranscriptHelper::PARAGRAPH_MIN
  end

  it "caps a paragraph when the speaker never pauses" do
    segments = Array.new(200) { |i| segment("نص متصل بلا توقف", i, i + 1) }

    paragraphs = helper.transcript_paragraphs("segments" => segments)

    expect(paragraphs.size).to be > 1
    expect(paragraphs.map(&:length).max).to be < TranscriptHelper::PARAGRAPH_MAX + 30
    expect(paragraphs.join(" ")).to eq(segments.map { _1["text"].strip }.join(" "))
  end

  it "cuts plain text between words when there are no segments" do
    text = ([ "كلمة" ] * 500).join(" ")

    paragraphs = helper.transcript_paragraphs("text" => text)

    expect(paragraphs.size).to be > 1
    expect(paragraphs.join(" ")).to eq(text)
    expect(paragraphs.map(&:length).max).to be <= TranscriptHelper::PARAGRAPH_MAX
  end

  it "returns nothing for an empty transcript" do
    expect(helper.transcript_paragraphs("text" => "", "segments" => [])).to eq([])
  end
end
