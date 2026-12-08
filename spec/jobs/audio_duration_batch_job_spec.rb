# frozen_string_literal: true

require "rails_helper"

RSpec.describe AudioDurationBatchJob do
  let(:dir) { Pathname(Dir.mktmpdir("audio_duration_batch")) }

  after { FileUtils.rm_rf(dir) }

  def lesson_with_final(path, content_type: "audio/mpeg")
    create(:lesson, duration: nil).tap do |lesson|
      lesson.final_audio.attach(io: File.open(path), filename: "final.mp3", content_type:)
    end
  end

  it "stores the length that plays, not a header estimate" do
    lesson = lesson_with_final(make_vbr_without_xing(dir.join("vbr.mp3")))

    described_class.perform_now

    expect(lesson.reload.duration).to eq(30)
  end

  it "fills a good record even when more than a batch of records can't be measured" do
    File.write(dir.join("page.mp3"), "<html>Not Found</html>")
    stub_const("AudioDurationBatchJob::BATCH_LIMIT", 2)
    broken = Array.new(3) { lesson_with_final(dir.join("page.mp3"), content_type: "text/html") }
    good = lesson_with_final(Rails.root.join("spec/files/audio.mp3"))

    20.times { described_class.perform_now } # each run misses the good one with p = 1/2

    expect(good.reload.duration).to be_positive
    expect(broken.map { _1.reload.duration }).to all(be_nil)
  end
end
