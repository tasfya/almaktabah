# frozen_string_literal: true

require "rails_helper"
require "rake"
require "csv"

RSpec.describe "audio:fix_durations", type: :task do
  let(:task) { Rake::Task["audio:fix_durations"] }
  let(:dir) { Pathname(Dir.mktmpdir("fix_durations")) }
  let(:report) { dir.join("report.csv") }

  before :all do
    Rake.application.rake_require "tasks/audio_durations"
    Rake::Task.define_task(:environment)
  end

  before { task.reenable }

  after { FileUtils.rm_rf(dir) }

  def lesson_with_final(path, duration:, content_type: "audio/mpeg")
    create(:lesson, duration:).tap do |lesson|
      lesson.final_audio.attach(io: File.open(path), filename: "final.mp3", content_type:)
    end
  end

  def run(apply: false, models: "Lesson")
    vars = { "OUT" => report.to_s, "MODELS" => models, "THREADS" => "2", "APPLY" => (apply ? "1" : nil) }
    previous = vars.keys.index_with { ENV[_1] }
    vars.each { ENV[_1] = _2 }
    expect { task.invoke }.to output.to_stdout
  ensure
    previous.each { ENV[_1] = _2 }
  end

  let!(:estimated) do
    path = make_vbr_without_xing(dir.join("vbr.mp3"))
    lesson_with_final(path, duration: AudioDuration.header(path).seconds.to_i)
  end
  let!(:missing) { lesson_with_final(Rails.root.join("spec/files/audio.mp3"), duration: nil) }
  let!(:right) do
    lesson_with_final(Rails.root.join("spec/files/audio.mp3"), duration: nil).tap do |lesson|
      lesson.update_column(:duration, AudioDuration.measure(Rails.root.join("spec/files/audio.mp3")).to_i)
    end
  end
  let!(:broken) do
    File.write(dir.join("page.mp3"), "<html>Not Found</html>")
    lesson_with_final(dir.join("page.mp3"), duration: 100, content_type: "text/html")
  end

  it "reports without writing in a dry run" do
    expect { run }.not_to(change { [ estimated, missing, right, broken ].map { _1.reload.duration } })

    rows = CSV.read(report, headers: true).to_h { [ _1["id"].to_i, _1["status"] ] }
    expect(rows).to eq(estimated.id => "changed", missing.id => "changed", broken.id => "error")
  end

  it "writes what plays with APPLY=1 and leaves right and unmeasurable values alone" do
    run(apply: true)

    expect(estimated.reload.duration).to eq(30)
    expect(missing.reload.duration).to be_positive
    expect(right.reload.duration).to eq(AudioDuration.measure(Rails.root.join("spec/files/audio.mp3")).to_i)
    expect(broken.reload.duration).to eq(100)
    expect(CSV.read(report, headers: true).find { _1["id"].to_i == estimated.id }.to_h)
      .to include("blob_id" => estimated.final_audio.blob.id.to_s, "new" => "30")
  end

  it "leaves the record alone when the decode fails" do
    allow(AudioDuration).to receive(:decoded).and_raise(AudioDuration::Error, "stream ended")

    expect { run(apply: true) }.not_to(change { estimated.reload.duration })
    expect(CSV.read(report, headers: true).find { _1["id"].to_i == estimated.id }["status"]).to eq("error")
  end

  it "reindexes a corrected lecture, whose duration is searchable" do
    lecture = create(:lecture, duration: nil)
    lecture.final_audio.attach(io: File.open(Rails.root.join("spec/files/audio.mp3")), filename: "f.mp3",
                               content_type: "audio/mpeg")

    expect { run(apply: true, models: "Lecture") }
      .to have_enqueued_job(Typesense::TypesenseJob).with(lecture, "typesense_index!")
    expect(lecture.reload.duration).to be_positive
  end

  it "refuses to overwrite an earlier report" do
    File.write(report, "earlier")

    expect { run }.to raise_error(SystemExit)
    expect(File.read(report)).to eq("earlier")
  end
end
