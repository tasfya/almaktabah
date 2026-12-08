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
    defaults = { doubled_blob_id: doubled.id }
    defaults[:audio_blob_id] = audio.id unless overrides.key?(:audio_blob_id)
    described_class.new(lesson.reload, dry_run:, **defaults, **overrides).call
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
    served = lesson.final_audio.blob
    served.update!(metadata: served.metadata.merge("trimmed_from_blob_id" => 0))

    expect(purge).to have_attributes(status: :refused, message: /not trimmed from/)
  end

  it "refuses a blob that another record also uses" do
    age(9)
    create(:lesson).audio.attach(audio)

    expect(purge).to have_attributes(status: :refused, message: /attached elsewhere/)
    expect(lesson.reload.audio).to be_attached
    expect(lesson.doubled_final_audio).to be_attached
  end

  it "finishes on a re-run after a storage failure" do
    age(9)
    failed = false
    allow(audio.service).to receive(:delete).and_wrap_original do |original, key|
      raise IOError, "down" if key == audio.key && !failed && (failed = true)

      original.call(key)
    end

    expect { purge }.to raise_error(IOError)
    expect(lesson.reload.doubled_final_audio).to be_attached
    expect(lesson.audio).to be_attached

    expect(purge.status).to eq(:purged)
    expect(ActiveStorage::Blob.where(id: [ doubled.id, audio.id ])).to be_empty
    expect(audio.service.exist?(audio.key)).to be(false)
  end

  it "refuses when the search index cannot be updated" do
    age(9)
    lesson.define_singleton_method(:typesense_index!) { raise "search down" }

    expect(purge).to have_attributes(status: :refused, message: /reindex failed/)
    expect(lesson.doubled_final_audio).to be_attached
  end

  it "keeps a record with no original upload working (blank audio column)" do
    age(9)
    lesson.audio.purge

    expect(purge(audio_blob_id: "").status).to eq(:purged)
    expect(lesson.reload.doubled_final_audio).not_to be_attached
  end

  it "never accepts a grace below a week" do
    age(3)

    expect(purge(grace: 0.days)).to have_attributes(status: :refused, message: /less than/)
  end

  it "lists eligible records only after the grace period" do
    expect(described_class.eligible(Lesson)).to be_empty
    age(9)
    expect(described_class.eligible(Lesson)).to eq([ lesson ])
  end
end
