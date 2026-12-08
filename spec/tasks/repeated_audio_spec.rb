# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "audio:trim_repeated", type: :task do
  let(:task) { Rake::Task["audio:trim_repeated"] }
  let(:dir) { Pathname(Dir.mktmpdir("repeated_audio")) }
  let(:lesson) { create(:lesson) }
  let(:blob) { lesson.final_audio.blob }
  let(:row) { "Lesson,#{lesson.id},#{blob.id},#{blob.checksum},#{RepeatedAudioDetector.call(dir.join('twice.mp3')).split}" }

  before :all do
    Rake.application.rake_require "tasks/repeated_audio"
    Rake::Task.define_task(:environment)
  end

  before do
    task.reenable
    make_recording(dir.join("twice.mp3"), seeds: [ 1, 1 ])
    lesson.final_audio.attach(io: File.open(dir.join("twice.mp3")), filename: "1.mp3", content_type: "audio/mpeg")
    blob.analyze
  end

  after { FileUtils.rm_rf(dir) }

  def with_env(vars)
    previous = vars.keys.index_with { ENV[_1] }
    vars.each { ENV[_1] = _2 }
    yield
  ensure
    previous.each { ENV[_1] = _2 }
  end

  it "only plans without APPLY=1" do
    with_env("ROWS" => row, "APPLY" => nil) do
      expect { task.invoke }.to output(/dry run.*would trim.*planned 1/m).to_stdout
    end
    expect(lesson.reload.final_audio.blob).to eq(blob)
  end

  it "stops after LIMIT rows" do
    other = create(:lesson)
    other.final_audio.attach(io: File.open(dir.join("twice.mp3")), filename: "2.mp3", content_type: "audio/mpeg")
    other_row = "Lesson,#{other.id},#{other.final_audio.blob.id},#{other.final_audio.blob.checksum},12"

    with_env("ROWS" => "#{row}\n#{other_row}", "APPLY" => nil, "LIMIT" => "1") do
      expect { task.invoke }.to output(/Done: planned 1;/).to_stdout
    end
  end

  it "uploads without serving with STAGE=1" do
    with_env("ROWS" => row, "STAGE" => "1", "APPLY" => nil) do
      expect { task.invoke }.to output(/STAGE.*staged .*\.single\.mp3.*staged 1/m).to_stdout
    end
    expect(lesson.reload.final_audio.blob).to eq(blob)
  end

  it "refuses STAGE and APPLY together" do
    with_env("ROWS" => row, "STAGE" => "1", "APPLY" => "1") do
      expect { task.invoke }.to raise_error(SystemExit).and output(/separate steps/).to_stderr
    end
  end

  it "serves staged copies with APPLY=1 and reports unknown records" do
    with_env("ROWS" => row, "STAGE" => "1") { expect { task.invoke }.to output.to_stdout }
    task.reenable
    with_env("ROWS" => "#{row}\nLesson,0,1,x,1", "APPLY" => "1") do
      expect { task.invoke }.to output(/Lesson 0: refused, no such record.*refused 1, trimmed 1/m).to_stdout
    end
    expect(lesson.reload.doubled_final_audio.blob).to eq(blob)
  end
end
