# frozen_string_literal: true

require "rails_helper"

RSpec.describe PurgeOriginalAudioBatchJob do
  let(:file) { Rails.root.join("spec/files/audio.mp3") }

  def lesson_with_matching_final
    create(:lesson).tap do |lesson|
      lesson.audio.attach(io: File.open(file), filename: "a.mp3", content_type: "audio/mpeg")
      lesson.final_audio.attach(io: File.open(file), filename: "a.mp3", content_type: "audio/mpeg")
    end
  end

  it "purges an original whose final has the same duration" do
    lesson = lesson_with_matching_final

    described_class.perform_now(model_type: "Lesson")

    expect(lesson.reload.audio).not_to be_attached
  end

  # After trimming a doubled final, the final matches the doubled original's
  # header duration although the original still holds both copies.
  it "keeps the original of a record whose doubled final was trimmed" do
    lesson = lesson_with_matching_final
    lesson.doubled_final_audio.attach(io: File.open(file), filename: "d.mp3", content_type: "audio/mpeg")

    described_class.perform_now(model_type: "Lesson")

    expect(lesson.reload.audio).to be_attached
  end
end
