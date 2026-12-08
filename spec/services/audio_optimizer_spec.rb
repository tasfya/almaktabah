# frozen_string_literal: true

require "rails_helper"

RSpec.describe AudioOptimizer do
  let(:dir) { Pathname(Dir.mktmpdir("audio_optimizer")) }
  let(:single) { dir.join("single.mp3") }
  let(:output) { dir.join("out.mp3") }

  before do
    system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
           "-c:a", "libmp3lame", "-b:a", "64k", single.to_s, exception: true)
  end

  after { FileUtils.rm_rf(dir) }

  def duration(path)
    FFMPEG::Movie.new(path.to_s).duration
  end

  it "optimizes a normal file to the same length" do
    described_class.new(single, output).optimize
    expect(duration(output)).to be_within(0.5).of(duration(single))
  end

  # Telegram MP3s are often VBR without a Xing header: ffprobe then estimates
  # the duration from the first frames' bitrate, which can be far off.
  context "when the input is VBR without a Xing header" do
    let(:vbr) { dir.join("vbr.mp3") }

    before do
      system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=mono:d=10",
             "-f", "lavfi", "-i", "anoisesrc=duration=20:amplitude=0.5",
             "-filter_complex", "[0][1]concat=n=2:v=0:a=1", "-ac", "1",
             "-c:a", "libmp3lame", "-q:a", "0", "-write_xing", "0", vbr.to_s, exception: true)
      expect(duration(vbr)).not_to be_within(2).of(30)
    end

    it "checks the output against the decoded length, not the header estimate" do
      described_class.new(vbr, output).optimize
      expect(duration(output)).to be_within(0.5).of(30)
    end
  end

  context "when the transcode comes out short" do
    before do
      movie = instance_double(FFMPEG::Movie, duration: duration(single))
      allow(movie).to receive(:transcode) do |path|
        system("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=0.5",
               "-c:a", "libmp3lame", "-b:a", "32k", path.to_s, exception: true)
      end
      allow(FFMPEG::Movie).to receive(:new).and_return(movie)
    end

    it "raises" do
      expect { described_class.new(single, output).optimize }.to raise_error(/Duration mismatch/)
    end
  end

  context "when the source is cut short but its header states the full length" do
    let(:truncated) { dir.join("truncated.mp3") }

    before do
      full = dir.join("full.mp3")
      system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=10",
             "-c:a", "libmp3lame", "-b:a", "64k", full.to_s, exception: true)
      File.binwrite(truncated, File.binread(full, File.size(full) / 2))
    end

    it "raises" do
      expect { described_class.new(truncated, output).optimize }.to raise_error(/Duration mismatch in source/)
    end
  end

  # Some imported files are one MP3 written twice back to back: the header
  # describes one copy while decoding plays both.
  context "when the file is two identical copies of one recording" do
    let(:doubled) { dir.join("doubled.mp3") }

    before { File.binwrite(doubled, File.binread(single) * 2) }

    it "optimizes a single copy" do
      described_class.new(doubled, output).optimize
      expect(duration(output)).to be_within(0.5).of(duration(single))
    end

    it "leaves the input file untouched" do
      expect { described_class.new(doubled, output).optimize }.not_to change { File.binread(doubled) }
    end
  end
end
