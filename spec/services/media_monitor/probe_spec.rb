# frozen_string_literal: true

require "rails_helper"

RSpec.describe MediaMonitor::Probe do
  let(:mp3) { File.binread(Rails.root.join("spec/files/audio.mp3")) }

  describe ".browser_uri" do
    it "reads a raw ? as the start of the query and drops what follows a raw #, as a browser does" do
      expect(described_class.browser_uri("https://bucket.3ilm.org/a/سؤال ?.mp3").path).to eq("/a/%D8%B3%D8%A4%D8%A7%D9%84%20")
      expect(described_class.browser_uri("https://bucket.3ilm.org/a/b #2.mp3").path).to eq("/a/b%20")
    end

    it "keeps an escaped ? and # in the path" do
      uri = described_class.browser_uri("https://bucket.3ilm.org/a/b%20%3F%232.mp3")
      expect(uri.path).to eq("/a/b%20%3F%232.mp3")
      expect(uri.query).to be_nil
    end

    it "escapes brackets that Ruby's URI parser rejects" do
      expect(described_class.browser_uri("https://bucket.3ilm.org/a/[x].mp3").path).to eq("/a/%5Bx%5D.mp3")
    end
  end

  describe ".fetch" do
    let(:url) { "https://bucket.3ilm.org/a/b.mp3" }

    it "asks for one byte and is ok on 206" do
      stub = stub_request(:get, url).with(headers: { "Range" => "bytes=0-0" }).to_return(status: 206, body: "x")
      expect(described_class.fetch(url).first).to be_ok
      expect(stub).to have_been_requested
    end

    it "returns the first bytes when sampling" do
      stub_request(:get, url).with(headers: { "Range" => "bytes=0-262143" }).to_return(status: 206, body: mp3)
      answer, bytes = described_class.fetch(url, sample: true)
      expect(answer).to be_ok
      expect(bytes.bytesize).to eq([ mp3.bytesize, described_class::SAMPLE_BYTES ].min)
    end

    it "calls 404 (R2) and 403 (Hetzner) broken" do
      stub_request(:get, url).to_return(status: 404).then.to_return(status: 403)
      expect(described_class.fetch(url).first).to have_attributes(outcome: :broken, reason: "HTTP 404")
      expect(described_class.fetch(url).first).to have_attributes(outcome: :broken, reason: "HTTP 403")
    end

    it "calls server errors and timeouts inconclusive" do
      stub_request(:get, url).to_return(status: 503).then.to_timeout
      expect(described_class.fetch(url).first.outcome).to eq(:inconclusive)
      expect(described_class.fetch(url).first.outcome).to eq(:inconclusive)
    end
  end

  describe ".decodable" do
    it "accepts the start of an mp3" do
      expect(described_class.decodable(mp3.byteslice(0, 64 * 1024), url: "https://x/a.mp3", content_type: "audio/mpeg")).to be_ok
    end

    it "accepts an mp3 whose cover image fills the whole sample, by probing the file itself" do
      Dir.mktmpdir do |dir|
        cover, covered = File.join(dir, "cover.png"), File.join(dir, "covered.mp3")
        system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "nullsrc=s=600x600,geq=random(1)*255:random(1)*255:random(1)*255",
               "-frames:v", "1", cover, exception: true)
        system("ffmpeg", "-v", "error", "-i", Rails.root.join("spec/files/audio.mp3").to_s, "-i", cover,
               "-map", "0:a", "-map", "1", "-c", "copy", "-id3v2_version", "3", covered, exception: true)
        sample = File.binread(covered, described_class::SAMPLE_BYTES)

        expect(described_class.decodable(sample, url: covered, content_type: "audio/mpeg")).to be_ok
      end
    end

    it "rejects an HTML page stored as audio" do
      answer = described_class.decodable("<html><body>Not Found</body></html>", url: "https://x/a.mp3", content_type: "text/html")
      expect(answer).to have_attributes(outcome: :broken, reason: "not decodable audio (text/html)")
    end
  end

  describe ".youtube" do
    def oembed(id) = %r{\Ahttps://www\.youtube\.com/oembed\?.*#{id}}

    it "is ok when oEmbed answers 200" do
      stub_request(:get, oembed("abcdefghijk")).to_return(status: 200, body: "{}")
      expect(described_class.youtube("abcdefghijk")).to be_ok
    end

    it "calls private (403), deleted (404) and not embeddable (401) videos broken" do
      stub_request(:get, oembed("abcdefghijk")).to_return(status: 403).then.to_return(status: 404).then.to_return(status: 401)
      3.times { expect(described_class.youtube("abcdefghijk")).to be_broken }
    end

    it "calls rate limiting inconclusive" do
      stub_request(:get, oembed("abcdefghijk")).to_return(status: 429)
      expect(described_class.youtube("abcdefghijk").outcome).to eq(:inconclusive)
    end

    it "calls a link that holds no video id broken without asking YouTube" do
      expect(described_class.youtube(nil)).to have_attributes(outcome: :broken, reason: "not a YouTube video link")
    end
  end
end
