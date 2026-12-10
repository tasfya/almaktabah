# frozen_string_literal: true

require "rails_helper"

RSpec.describe RepeatedAudioTrimmer do
  let(:dir) { Pathname(Dir.mktmpdir("repeated_audio")) }
  let(:lesson) { create(:lesson, duration: 24) }
  let(:original) { lesson.final_audio.blob }
  let(:split) { RepeatedAudioDetector.call(dir.join("twice.mp3")).split }

  before do
    make_recording(dir.join("twice.mp3"), seeds: [ 1, 1 ])
    lesson.final_audio.attach(io: File.open(dir.join("twice.mp3")), filename: "12.mp3", content_type: "audio/mpeg")
    original.analyze
  end

  after { FileUtils.rm_rf(dir) }

  def trim(mode: :stage, record: lesson, blob: original, **overrides)
    described_class.new(record.reload, blob_id: blob.id, checksum: blob.checksum, split:, mode:, **overrides).call
  end

  def serve(**options)
    trim(mode: :stage, **options)
    trim(mode: :apply, **options)
  end

  it "serves the first copy from a new blob and keeps the original attached" do
    result = serve

    expect(result.status).to eq(:trimmed)
    lesson.reload
    expect(lesson.final_audio.blob).not_to eq(original)
    expect(lesson.final_audio.blob.key).to eq(described_class.new_key(original.key))
    expect(lesson.final_audio.blob.metadata).to include("duration" => be_within(0.2).of(12), "trimmed_from_blob_id" => original.id)
    expect(lesson.doubled_final_audio.blob).to eq(original)
    expect(original.service.exist?(original.key)).to be(true)
    expect(lesson.duration).to eq(12)
    expect(RepeatedAudioDetector.call(ActiveStorage::Blob.service.path_for(lesson.final_audio.blob.key)).verdict).to eq(:single)
  end

  it "reindexes a record whose search document carries the audio URL" do
    lecture = create(:lecture)
    lecture.final_audio.attach(io: File.open(dir.join("twice.mp3")), filename: "l.mp3", content_type: "audio/mpeg")
    blob = lecture.final_audio.blob.tap(&:analyze)

    expect { serve(record: lecture, blob:) }
      .to have_enqueued_job(Typesense::TypesenseJob).with(lecture, "typesense_index!")
  end

  it "keeps a fatwa's original too (fatwas have no duration column)" do
    fatwa = create(:fatwa)
    fatwa.final_audio.attach(io: File.open(dir.join("twice.mp3")), filename: "f.mp3", content_type: "audio/mpeg")
    blob = fatwa.final_audio.blob.tap(&:analyze)

    result = serve(record: fatwa, blob:)

    expect(result.status).to eq(:trimmed)
    expect(fatwa.reload.doubled_final_audio.blob).to eq(blob)
  end

  it "keeps the cover art" do
    system("ffmpeg", "-v", "error", "-y", "-i", dir.join("twice.mp3").to_s, "-f", "lavfi", "-i", "nullsrc=s=256x256:d=1,geq=random(1)*255:128:128",
           "-map", "0:a", "-map", "1:v", "-c:a", "copy", "-c:v", "png", "-disposition:v", "attached_pic",
           dir.join("cover.mp3").to_s, exception: true)
    lesson.final_audio.attach(io: File.open(dir.join("cover.mp3")), filename: "12.mp3", content_type: "audio/mpeg")
    blob = lesson.reload.final_audio.blob.tap(&:analyze)

    result = serve(blob:)

    expect(result).to have_attributes(status: :trimmed)
    streams = `ffprobe -v error -show_entries stream=codec_type -of csv=p=0 #{ActiveStorage::Blob.service.path_for(lesson.reload.final_audio.blob.key).shellescape}`
    expect(streams.split).to eq(%w[audio video])
  end

  it "keeps a JPEG cover that is tagged as PNG" do
    system("ffmpeg", "-v", "error", "-y", "-i", dir.join("twice.mp3").to_s, "-f", "lavfi", "-i", "nullsrc=s=64x64:d=1",
           "-map", "0:a", "-map", "1:v", "-c:a", "copy", "-c:v", "mjpeg", "-disposition:v", "attached_pic",
           dir.join("jpeg.mp3").to_s, exception: true)
    File.binwrite(dir.join("mislabelled.mp3"), File.binread(dir.join("jpeg.mp3")).sub("image/jpeg", "image/png\0"))
    lesson.final_audio.attach(io: File.open(dir.join("mislabelled.mp3")), filename: "12.mp3", content_type: "audio/mpeg")
    blob = lesson.reload.final_audio.blob.tap(&:analyze)

    expect(trim(blob:)).to have_attributes(status: :staged)
    expect(trim(mode: :apply, blob:)).to have_attributes(status: :trimmed)
    path = ActiveStorage::Blob.service.path_for(lesson.reload.final_audio.blob.key)
    expect(`ffprobe -v error -show_entries stream=codec_name -of csv=p=0 #{path.shellescape}`.split).to eq(%w[mp3 mjpeg])
  end

  it "measures the duration by decoding when the header has none" do
    original.update!(metadata: original.metadata.merge("duration" => 0))

    staged = trim

    expect(staged).to have_attributes(status: :staged, old_duration: be_within(0.2).of(24), new_duration: be_within(0.2).of(12))
    expect(ActiveStorage::Blob.find(staged.new_blob_id).metadata["source_duration"]).to be_within(0.2).of(24)
    expect(trim(mode: :apply)).to have_attributes(status: :trimmed, old_duration: be_within(0.2).of(24))
    expect(lesson.reload.duration).to eq(12)
  end

  it "decodes a wrong header duration, and leaves a large cover out of the size check" do
    system("ffmpeg", "-v", "error", "-y", "-i", dir.join("twice.mp3").to_s, "-f", "lavfi", "-i", "nullsrc=s=1024x1024:d=1,geq=random(1)*255:128:128",
           "-map", "0:a", "-map", "1:v", "-c:a", "copy", "-c:v", "png", "-disposition:v", "attached_pic",
           dir.join("big_cover.mp3").to_s, exception: true)
    lesson.final_audio.attach(io: File.open(dir.join("big_cover.mp3")), filename: "12.mp3", content_type: "audio/mpeg")
    blob = lesson.reload.final_audio.blob.tap(&:analyze)
    blob.update!(metadata: blob.metadata.merge("duration" => 13.0))
    expect(blob.byte_size).to be > 2 * File.size(dir.join("twice.mp3"))

    expect(trim(blob:)).to have_attributes(status: :staged, old_duration: be_within(0.2).of(24))
  end

  it "refuses a split that is not half of the decoded duration either" do
    original.update!(metadata: original.metadata.merge("duration" => 0))

    expect(trim(split: 6.0)).to have_attributes(status: :refused, message: /not half of .* \(decoded\)/)
  end

  it "refuses a cut that holds less than one copy of audio" do
    original.update!(metadata: original.metadata.merge("bit_rate" => original.metadata["bit_rate"] * 2))

    result = trim

    expect(result).to have_attributes(status: :refused, message: /less than one copy/)
    expect(lesson.reload.final_audio.blob).to eq(original)
  end

  it "writes and uploads nothing on a dry run" do
    expect { expect(trim(mode: :dry_run).status).to eq(:planned) }
      .not_to change { [ ActiveStorage::Blob.count, ActiveStorage::Attachment.count, lesson.reload.duration ] }
  end

  it "skips a record that was already trimmed" do
    serve

    expect(trim(mode: :apply).status).to eq(:skipped)
    expect(trim(mode: :stage).status).to eq(:skipped)
  end

  it "refuses to serve a record that has no staged copy" do
    expect(trim(mode: :apply)).to have_attributes(status: :refused, message: "nothing staged")
    expect(lesson.reload.final_audio.blob).to eq(original)
  end

  it "keeps the staged copy and the served file when the swap fails" do
    staged = trim
    allow(ActiveStorage::Attachment).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)

    expect { trim(mode: :apply) }.to raise_error(ActiveRecord::RecordInvalid)
    expect(lesson.reload.final_audio.blob).to eq(original)
    expect(ActiveStorage::Blob.exists?(staged.new_blob_id)).to be(true)

    allow(ActiveStorage::Attachment).to receive(:create!).and_call_original
    expect(trim(mode: :apply)).to have_attributes(status: :trimmed, new_blob_id: staged.new_blob_id)
  end

  it "stages a copy without serving it, then serves that same copy" do
    staged = trim(mode: :stage)

    expect(staged.status).to eq(:staged)
    expect(lesson.reload.final_audio.blob).to eq(original)
    expect(lesson.doubled_final_audio).not_to be_attached
    expect(lesson.duration).to eq(24)
    expect(trim(mode: :stage).status).to eq(:skipped)

    applied = trim(mode: :apply)

    expect(applied).to have_attributes(status: :trimmed, new_blob_id: staged.new_blob_id)
    expect(lesson.reload.final_audio.blob.id).to eq(staged.new_blob_id)
    expect(lesson.doubled_final_audio.blob).to eq(original)
    expect(lesson.duration).to eq(12)
  end

  it "restages an unserved copy at a new split" do
    first = trim(split: split + 0.3)
    expect(trim.status).to eq(:skipped)

    again = trim(restage: true)

    expect(again).to have_attributes(status: :staged, new_duration: be < first.new_duration - 0.2)
    expect(ActiveStorage::Blob.exists?(first.new_blob_id)).to be(false)
    expect(trim(mode: :apply)).to have_attributes(status: :trimmed, new_blob_id: again.new_blob_id)
  end

  describe ".revert" do
    def revert(**options) = described_class.revert(lesson.reload, blob_id: original.id, **options)

    it "serves the doubled original again, keeps the cut in storage, and lets it be cut again" do
      cut = serve.new_blob_id

      expect(revert).to have_attributes(status: :planned, old_blob_id: cut)
      expect(lesson.reload.final_audio.blob.id).to eq(cut)

      expect(revert(dry_run: false).status).to eq(:reverted)
      lesson.reload
      expect(lesson.final_audio.blob).to eq(original)
      expect(lesson.doubled_final_audio).not_to be_attached
      expect(lesson.duration).to eq(24)
      expect(ActiveStorage::Blob.find(cut).service.exist?(described_class.new_key(original.key))).to be(true)

      expect(trim(mode: :apply)).to have_attributes(status: :refused, message: "nothing staged")
      expect(trim.status).to eq(:staged)
      expect(trim(mode: :apply).status).to eq(:trimmed)
      expect(lesson.reload.final_audio.blob.key).to eq(described_class.new_key(original.key))
    end

    it "refuses a record that was not trimmed, or from another blob" do
      expect(revert).to have_attributes(status: :refused, message: "not trimmed")

      serve
      result = described_class.revert(lesson.reload, blob_id: original.id + 1, dry_run: false)

      expect(result.status).to eq(:refused)
      expect(lesson.reload.doubled_final_audio.blob).to eq(original)
    end
  end

  it "stages again over a copy whose upload never reached storage" do
    broken = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("x"), filename: "12.mp3",
                                                    key: described_class.new_key(original.key),
                                                    metadata: { "trimmed_from_blob_id" => original.id })
    broken.service.delete(broken.key)

    expect(trim(mode: :apply)).to have_attributes(status: :refused, message: "nothing staged")
    expect(trim.status).to eq(:staged)
    expect(ActiveStorage::Blob.exists?(broken.id)).to be(false)
  end

  it "refuses when the new key belongs to something else" do
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new("x"), filename: "x.mp3", key: described_class.new_key(original.key))

    expect(trim.status).to eq(:refused)
    expect(lesson.reload.final_audio.blob).to eq(original)
  end

  it "keeps the original when the record is destroyed" do
    serve
    lesson.reload.destroy!

    expect(ActiveStorage::Blob.exists?(original.id)).to be(true)
  end

  it "refuses when the final_audio is no longer the scanned blob" do
    result = trim(checksum: "something-else==")

    expect(result.status).to eq(:refused)
    expect(lesson.reload.final_audio.blob).to eq(original)
  end

  it "refuses a split that does not give one copy's length" do
    result = trim(split: 20.0)

    expect(result.status).to eq(:refused)
    expect(lesson.reload.final_audio.blob).to eq(original)
  end

  it "keeps the second copy, and the cover, when the first is cut short" do
    make_recording(dir.join("once.mp3"), seeds: [ 1 ])
    system("ffmpeg", "-v", "error", "-y", "-i", dir.join("once.mp3").to_s, "-i", dir.join("once.mp3").to_s,
           "-f", "lavfi", "-i", "nullsrc=s=64x64:d=1,geq=random(1)*255:128:128",
           "-filter_complex", "[0:a]atrim=0:11.5[a];[a][1:a]concat=n=2:v=0:a=1[out]", "-map", "[out]", "-map", "2:v",
           "-c:a", "libmp3lame", "-b:a", "32k", "-c:v", "png", "-disposition:v", "attached_pic",
           dir.join("short_first.mp3").to_s, exception: true)
    fatwa = create(:fatwa)
    fatwa.final_audio.attach(io: File.open(dir.join("short_first.mp3")), filename: "f.mp3", content_type: "audio/mpeg")
    blob = fatwa.final_audio.blob.tap(&:analyze)
    options = { blob_id: blob.id, checksum: blob.checksum, split: 11.5, keep: :second }

    expect(described_class.new(fatwa, mode: :stage, **options).call.status).to eq(:staged)
    expect(described_class.new(fatwa.reload, mode: :apply, **options).call.status).to eq(:trimmed)
    served = fatwa.reload.final_audio.blob
    expect(served.metadata).to include("duration" => be_within(0.2).of(12), "trimmed_from_blob_id" => blob.id)
    expect(fatwa.doubled_final_audio.blob).to eq(blob)
    streams = `ffprobe -v error -show_entries stream=codec_type -of csv=p=0 #{ActiveStorage::Blob.service.path_for(served.key).shellescape}`
    expect(streams.split).to eq(%w[audio video])
  end

  it "refuses to keep anything but the first or second copy" do
    expect { trim(keep: :both) }.to raise_error(ArgumentError, /keep/)
  end

  it "refuses to keep the second copy of a VBR file, whose length players could not tell" do
    # A burst of noise opens the second copy: its first frame's bitrate is far above the rest.
    system("ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=f=440:d=12:r=22050",
           "-f", "lavfi", "-i", "anoisesrc=d=0.4:c=white:r=22050:a=0.5", "-f", "lavfi", "-i", "sine=f=440:d=11.6:r=22050",
           "-filter_complex", "[0:a][1:a][2:a]concat=n=3:v=0:a=1[out]",
           "-map", "[out]", "-c:a", "libmp3lame", "-q:a", "6", dir.join("vbr.mp3").to_s, exception: true)
    fatwa = create(:fatwa)
    fatwa.final_audio.attach(io: File.open(dir.join("vbr.mp3")), filename: "v.mp3", content_type: "audio/mpeg")
    blob = fatwa.final_audio.blob.tap(&:analyze)

    result = described_class.new(fatwa, blob_id: blob.id, checksum: blob.checksum, split: 12, keep: :second).call
    expect(result).to have_attributes(status: :refused, message: /header says/)
  end
end
