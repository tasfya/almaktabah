# frozen_string_literal: true

require "rails_helper"

RSpec.describe AudioDuration do
  let(:dir) { Pathname(Dir.mktmpdir("audio_duration")) }

  after { FileUtils.rm_rf(dir) }

  it "trusts a header that states the duration" do
    path = dir.join("cbr.mp3")
    system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=5",
           "-c:a", "libmp3lame", "-b:a", "64k", path.to_s, exception: true)

    expect(described_class.header(path).estimated).to be(false)
    expect(described_class.measure(path)).to be_within(0.1).of(5)
  end

  it "decodes a file whose header duration is a bitrate estimate" do
    path = make_vbr_without_xing(dir.join("vbr.mp3"))
    header = described_class.header(path)

    expect(header.estimated).to be(true)
    expect(header.seconds).not_to be_within(2).of(30)
    expect(described_class.measure(path)).to be_within(0.1).of(30)
  end

  it "raises on a file that is not audio" do
    path = dir.join("page.mp3")
    File.write(path, "<html>Not Found</html>")

    expect { described_class.measure(path) }.to raise_error(AudioDuration::Error)
  end
end
