# frozen_string_literal: true

require "rails_helper"

RSpec.describe StoredFileHelper, type: :helper do
  let(:lecture) { create(:lecture) }

  before do
    lecture.audio.blob.update!(key: "scholars/محمد-بن-رمزان/lectures/كيف-نحقق-التوحيد.mp3")
  end

  it "checks the bucket for the blob's key" do
    allow(lecture.audio.blob.service).to receive(:exist?).and_return(false)

    expect(helper.stored_file_available?(lecture.audio)).to be(false)
    expect(lecture.audio.blob.service).to have_received(:exist?).with(lecture.audio.blob.key)
  end

  # The cache store passes keys on as binary strings, and an Arabic one then
  # reaches JSON serialisation (error tracing) as invalid binary.
  it "caches under an ASCII key" do
    allow(lecture.audio.blob.service).to receive(:exist?).and_return(true)
    keys = []
    callback = ->(*, payload) { keys << payload[:key] }

    ActiveSupport::Notifications.subscribed(callback, /\Acache_/) do
      helper.stored_file_available?(lecture.audio)
    end

    expect(keys).not_to be_empty
    expect(keys).to all(be_ascii_only)
  end
end
