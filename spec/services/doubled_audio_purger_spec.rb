# frozen_string_literal: true

require "rails_helper"

RSpec.describe DoubledAudioPurger do
  let(:dir) { Pathname(Dir.mktmpdir("doubled_purge")) }
  let(:lesson) { create(:lesson) }
  let(:doubled) { lesson.doubled_final_audio.blob }
  let(:audio) { lesson.audio.blob }

  before do
    make_recording(dir.join("twice.mp3"), seeds: [ 1, 1 ])
    lesson.final_audio.attach(io: File.open(dir.join("twice.mp3")), filename: "1.mp3", content_type: "audio/mpeg")
    lesson.audio.attach(io: File.open(dir.join("twice.mp3")), filename: "orig.mp3", content_type: "audio/mpeg")
    blob = lesson.reload.final_audio.blob.tap(&:analyze)
    split = RepeatedAudioDetector.call(dir.join("twice.mp3")).split
    %i[stage apply].each { RepeatedAudioTrimmer.new(lesson.reload, blob_id: blob.id, checksum: blob.checksum, split:, mode: _1).call }
    lesson.reload
  end

  after { FileUtils.rm_rf(dir) }

  def purge(dry_run: false, **overrides)
    described_class.new(lesson.reload, doubled_blob_id: doubled.id, audio_blob_id: audio.id, dry_run:, **overrides).call
  end

  def age(days) = lesson.doubled_final_audio_attachment.update_columns(created_at: days.days.ago)

  it "deletes the doubled final and the original upload, and keeps their keys on the served blob" do
    age(9)
    keys = [ doubled.key, audio.key ]
    served = lesson.final_audio.blob

    expect(purge.status).to eq(:purged)
    expect(ActiveStorage::Blob.where(key: keys)).to be_empty
    expect(lesson.reload.final_audio.blob).to eq(served)
    expect(lesson.doubled_final_audio).not_to be_attached
    expect(lesson.audio).not_to be_attached
    expect(served.reload.metadata).to include("doubled_key" => keys[0], "original_audio_key" => keys[1])
  end

  it "waits until cached pages point at the trimmed copy" do
    age(2)

    expect(purge).to have_attributes(status: :refused, message: /less than/)
    expect(lesson.reload.doubled_final_audio).to be_attached
  end

  it "deletes nothing on a dry run" do
    age(9)

    expect { expect(purge(dry_run: true).status).to eq(:planned) }.not_to change(ActiveStorage::Blob, :count)
  end

  it "refuses when the rows do not match the record" do
    age(9)

    expect(purge(audio_blob_id: nil).status).to eq(:refused)
    expect(purge(doubled_blob_id: 0).status).to eq(:refused)
    expect(lesson.reload.audio).to be_attached
  end

  it "refuses when the served file was not trimmed from the doubled one" do
    age(9)
    lesson.final_audio_attachment.update!(blob: doubled)

    expect(purge).to have_attributes(status: :refused, message: /not trimmed from/)
  end

  it "lists eligible records only after the grace period" do
    expect(described_class.eligible(Lesson)).to be_empty
    age(9)
    expect(described_class.eligible(Lesson)).to eq([ lesson ])
  end
end
