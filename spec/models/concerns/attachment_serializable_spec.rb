# frozen_string_literal: true

require "rails_helper"

RSpec.describe AttachmentSerializable do
  describe ".public_media_url" do
    {
      "question mark" => "fatwas/ما حكم الصلاة؟ ?.mp3",
      "hash" => "lessons/الدرس #3.mp3",
      "spaces" => "lectures/a b  c.mp3",
      "Arabic" => "lectures/شرح كتاب التوحيد.mp3",
      "percent and plus" => "lectures/50% off+more.mp3"
    }.each do |name, key|
      it "keeps a key with #{name} as one path" do
        uri = URI.parse(described_class.public_media_url(key))

        expect(uri.host).to eq("bucket.3ilm.org")
        expect(uri.query).to be_nil
        expect(uri.fragment).to be_nil
        expect(URI.decode_uri_component(uri.path.delete_prefix("/"))).to eq(key)
      end
    end

    it "keeps the slashes between segments" do
      expect(described_class.public_media_url("a b/c?d/e.mp3")).to eq("https://bucket.3ilm.org/a%20b/c%3Fd/e.mp3")
    end

    it "escapes Arabic once" do
      expect(described_class.public_media_url("س.mp3")).to eq("https://bucket.3ilm.org/%D8%B3.mp3")
    end
  end

  describe "#attachment_url" do
    it "serves a public media file under its escaped key" do
      fatwa = create(:fatwa)
      fatwa.final_audio.attach(io: Rails.root.join("spec/files/audio.mp3").open, filename: "audio.mp3",
                               content_type: "audio/mpeg", key: "fatwas/هل يجوز؟ #1.mp3")

      expect(fatwa.attachment_url(fatwa.final_audio))
        .to eq("https://bucket.3ilm.org/fatwas/%D9%87%D9%84%20%D9%8A%D8%AC%D9%88%D8%B2%D8%9F%20%231.mp3")
    end
  end
end
