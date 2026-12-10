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

  it "cuts again over a staged copy with RESTAGE=1, and refuses it with APPLY=1" do
    with_env("ROWS" => row, "STAGE" => "1") { expect { task.invoke }.to output(/staged 1/).to_stdout }
    first = ActiveStorage::Blob.find_by(key: RepeatedAudioTrimmer.new_key(blob.key))

    task.reenable
    with_env("ROWS" => row, "RESTAGE" => "1") { expect { task.invoke }.to output(/STAGE.*staged 1/m).to_stdout }
    expect(ActiveStorage::Blob.find_by(key: first.key).id).not_to eq(first.id)

    task.reenable
    with_env("ROWS" => row, "RESTAGE" => "1", "APPLY" => "1") { expect { task.invoke }.to raise_error(SystemExit) }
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

RSpec.describe "audio:revert_trimmed", type: :task do
  let(:task) { Rake::Task["audio:revert_trimmed"] }
  let(:dir) { Pathname(Dir.mktmpdir("repeated_audio")) }
  let(:lesson) { create(:lesson) }
  let!(:doubled) do
    make_recording(dir.join("twice.mp3"), seeds: [ 1, 1 ])
    lesson.final_audio.attach(io: File.open(dir.join("twice.mp3")), filename: "1.mp3", content_type: "audio/mpeg")
    lesson.final_audio.blob.tap(&:analyze)
  end

  before :all do
    Rake.application.rake_require "tasks/repeated_audio"
    Rake::Task.define_task(:environment)
  end

  before do
    task.reenable
    split = RepeatedAudioDetector.call(dir.join("twice.mp3")).split
    %i[stage apply].each do |mode|
      RepeatedAudioTrimmer.new(lesson.reload, blob_id: doubled.id, checksum: doubled.checksum, split:, mode:).call
    end
  end

  after { FileUtils.rm_rf(dir) }

  def run(env)
    previous = env.keys.index_with { ENV[_1] }
    env.each { ENV[_1] = _2 }
    task.reenable
    task.invoke
  ensure
    previous.each { ENV[_1] = _2 }
  end

  it "only plans without APPLY=1, then serves the doubled original" do
    row = "Lesson,#{lesson.id},#{doubled.id}"

    expect { run("ROWS" => row, "APPLY" => nil) }.to output(/dry run.*would revert.*planned 1/m).to_stdout
    expect(lesson.reload.doubled_final_audio).to be_attached

    expect { run("ROWS" => row, "APPLY" => "1") }.to output(/reverted.*reverted 1/m).to_stdout
    expect(lesson.reload.final_audio.blob).to eq(doubled)
  end
end

RSpec.describe "audio:cut_transcripts", type: :task do
  let(:task) { Rake::Task["audio:cut_transcripts"] }
  let(:lesson) { create(:lesson, :with_final_audio) }
  let(:backup) { Rails.root.join("tmp", "cut_transcripts_#{SecureRandom.hex(4)}.jsonl") }
  let(:original) do
    { text: "أما بعد أما بعد", segments: [ { start: 0, end: 20, text: "أما بعد" }, { start: 20, end: 40, text: "أما بعد" } ], duration: 40 }.to_json
  end

  before :all do
    Rake.application.rake_require "tasks/repeated_audio"
    Rake::Task.define_task(:environment)
  end

  before do
    lesson.final_audio.blob.update!(metadata: { "duration" => 20.0, "trimmed_from_blob_id" => 1 })
    lesson.update_columns(transcription_json: original)
  end

  after { FileUtils.rm_f(backup) }

  def run(env, name = "audio:cut_transcripts")
    previous = env.keys.index_with { ENV[_1] }
    env.each { ENV[_1] = _2 }
    Rake::Task[name].reenable
    Rake::Task[name].invoke
  ensure
    previous.each { ENV[_1] = _2 }
  end

  it "only plans without APPLY=1, needs a BACKUP to apply, and keeps the transcript before the cut" do
    expect { run("APPLY" => nil, "IDS" => lesson.id.to_s) }.to output(/dry run.*planned 1/m).to_stdout
    expect(lesson.reload.transcription_json).to eq(original)

    expect { run("APPLY" => "1", "BACKUP" => nil) }.to raise_error(SystemExit)

    expect { run("APPLY" => "1", "BACKUP" => backup.to_s, "IDS" => nil) }.to output(/Lesson #{lesson.id}: cut.*cut 1/m).to_stdout
    expect(JSON.parse(lesson.reload.transcription_json)["text"]).to eq("أما بعد")
    expect(JSON.parse(File.read(backup))).to include("model" => "Lesson", "id" => lesson.id, "transcription_json" => original)

    expect { run({ "FILE" => backup.to_s, "APPLY" => "1" }, "audio:restore_transcripts") }.to output(/restored 1/).to_stdout
    expect(lesson.reload.transcription_json).to eq(original)
  end
end
