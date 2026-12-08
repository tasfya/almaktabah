# frozen_string_literal: true

require "rails_helper"

RSpec.describe RepeatedAudioDetector do
  let(:dir) { Pathname(Dir.mktmpdir("repeated_audio")) }

  after { FileUtils.rm_rf(dir) }

  it "finds a recording played twice and where the second copy starts" do
    result = described_class.call(make_recording(dir.join("twice.mp3"), seeds: [ 1, 1 ]))

    expect(result.verdict).to eq(:repeated)
    expect(result.split).to be_within(0.1).of(12)
    expect(result.waveform_median).to be > 0.9
  end

  it "does not flag two different recordings back to back" do
    result = described_class.call(make_recording(dir.join("two.mp3"), seeds: [ 1, 2 ]))

    expect(result.verdict).to eq(:single)
    expect(result.waveform_median).to be < 0.3
  end

  it "does not flag a single recording" do
    expect(described_class.call(make_recording(dir.join("one.mp3"), seeds: [ 3 ], seconds: 24)).verdict).to eq(:single)
  end

  it "does not flag a recording whose repeat covers only part of it" do
    result = described_class.call(make_recording(dir.join("partial.mp3"), seeds: [ 1, 2, 1 ], seconds: 8))

    expect(result.verdict).not_to eq(:repeated)
  end

  it "raises on a file that is not audio" do
    File.write(dir.join("page.mp3"), "<html></html>")

    expect { described_class.call(dir.join("page.mp3")) }.to raise_error(described_class::DecodeError)
  end
end
