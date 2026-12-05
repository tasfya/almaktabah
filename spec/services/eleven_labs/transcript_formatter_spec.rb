require "rails_helper"

RSpec.describe ElevenLabs::TranscriptFormatter do
  def word(text, start, finish)
    { "text" => text, "start" => start, "end" => finish, "type" => "word" }
  end

  def spacing(start)
    { "text" => " ", "start" => start, "end" => start + 0.04, "type" => "spacing" }
  end

  let(:response) do
    {
      "language_code" => "ara",
      "text" => " بارك الله فيكم. هذا سائل يقول ",
      "audio_duration_secs" => 105.6,
      "transcription_id" => "abc123",
      "words" => [
        word("بارك", 0.4, 0.7), spacing(0.7), word("الله", 0.74, 1.6), spacing(1.6),
        word("فيكم.", 1.64, 2.6), spacing(2.6),
        word("هذا", 2.7, 3.0), spacing(3.0), word("سائل", 3.04, 3.5),
        word("يقول", 5.0, 5.4)
      ]
    }
  end

  it "groups words into segments at sentence ends and long pauses" do
    expect(described_class.new(response).segments).to eq([
      { start: 0.4, end: 2.6, text: "بارك الله فيكم." },
      { start: 2.7, end: 3.5, text: "هذا سائل" },
      { start: 5.0, end: 5.4, text: "يقول" }
    ])
  end

  it "does not split a short sentence that ends with punctuation" do
    response["words"] = [ word("نعم.", 0.0, 0.5), word("بارك", 0.6, 1.0) ]

    expect(described_class.new(response).segments.size).to eq(1)
  end

  it "caps a segment at fifteen seconds of continuous speech" do
    response["words"] = (0...40).map { |i| word("كلمة", i * 0.5, i * 0.5 + 0.45) }

    lengths = described_class.new(response).segments.map { |s| s[:end] - s[:start] }
    expect(lengths).to all(be <= 15.5)
  end

  it "serialises the format TranscriptionConcern reads, marked with its provider" do
    json = JSON.parse(described_class.new(response).to_json)

    expect(json).to include(
      "text" => "بارك الله فيكم. هذا سائل يقول",
      "provider" => "elevenlabs",
      "model" => "scribe_v3",
      "transcription_id" => "abc123"
    )
    expect(json["segments"].first).to eq("start" => 0.4, "end" => 2.6, "text" => "بارك الله فيكم.")
    expect(json).not_to have_key("words")
  end
end
