# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "audio:purge_doubled", type: :task do
  let(:task) { Rake::Task["audio:purge_doubled"] }
  let(:dir) { Pathname(Dir.mktmpdir("doubled_purge")) }
  let(:lesson) { create(:lesson) }

  before :all do
    Rake.application.rake_require "tasks/doubled_audio_purge"
    Rake::Task.define_task(:environment)
  end

  before do
    task.reenable
    make_recording(dir.join("twice.mp3"), seeds: [ 1, 1 ])
    lesson.final_audio.attach(io: File.open(dir.join("twice.mp3")), filename: "1.mp3", content_type: "audio/mpeg")
    blob = lesson.final_audio.blob.tap(&:analyze)
    split = RepeatedAudioDetector.call(dir.join("twice.mp3")).split
    %i[stage apply].each { RepeatedAudioTrimmer.new(lesson.reload, blob_id: blob.id, checksum: blob.checksum, split:, mode: _1).call }
    lesson.reload.doubled_final_audio_attachment.update_columns(created_at: 9.days.ago)
  end

  after { FileUtils.rm_rf(dir) }

  def with_env(vars)
    previous = vars.keys.index_with { ENV[_1] }
    vars.each { ENV[_1] = _2 }
    yield
  ensure
    previous.each { ENV[_1] = _2 }
  end

  it "lists eligible rows with the keys to check in the backup" do
    with_env("ROWS" => nil, "APPLY" => nil) do
      expect { task.invoke }.to output(/ROW Lesson,#{lesson.id},#{lesson.doubled_final_audio.blob.id},#{lesson.audio.blob.id}\nKEY /).to_stdout
    end
  end

  it "refuses APPLY without rows" do
    with_env("ROWS" => nil, "APPLY" => "1") do
      expect { task.invoke }.to raise_error(SystemExit).and output(/needs ROWS/).to_stderr
    end
  end

  it "deletes with APPLY=1" do
    row = "Lesson,#{lesson.id},#{lesson.doubled_final_audio.blob.id},#{lesson.audio.blob.id}"
    with_env("ROWS" => row, "APPLY" => "1") do
      expect { task.invoke }.to output(/deleted 2.*purged 1/m).to_stdout
    end
    expect(lesson.reload.doubled_final_audio).not_to be_attached
    expect(lesson.audio).not_to be_attached
  end
end
