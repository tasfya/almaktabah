# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "search:reindex_escaped_urls", type: :task do
  include ActiveJob::TestHelper

  let(:task) { Rake::Task["search:reindex_escaped_urls"] }
  let!(:question) { attach(create(:fatwa), "fatwas/هل يجوز?.mp3") }
  let!(:numbered) { attach(create(:lecture), "lectures/الدرس #3.mp3") }
  let!(:percent) { attach(create(:lecture), "lectures/ربا 10% .mp3") }

  before :all do
    Rake.application.rake_require "tasks/search"
    Rake::Task.define_task(:environment)
  end

  before do
    task.reenable
    attach(create(:lecture), "lectures/شرح كتاب التوحيد.mp3")
    attach(create(:lesson), "lessons/الدرس #4.mp3")
    clear_enqueued_jobs
  end

  def attach(record, key)
    record.final_audio.attach(io: Rails.root.join("spec/files/audio.mp3").open, filename: "audio.mp3",
                              content_type: "audio/mpeg", key:)
    record
  end

  def with_apply(value)
    previous = ENV["APPLY"]
    ENV["APPLY"] = value
    yield
  ensure
    ENV["APPLY"] = previous
  end

  it "lists the indexed records whose keys need escaping, without queueing" do
    with_apply(nil) do
      expect { task.invoke }
        .to output(/Fatwa: 1 \(#{question.id}\)\nLecture: 2 \(#{[ numbered, percent ].map(&:id).sort.join(',')}\)\nDry run: 3 records/).to_stdout
    end
    expect(enqueued_jobs).to be_empty
  end

  it "queues their reindex with APPLY=1" do
    with_apply("1") do
      expect { task.invoke }.to output(/Done: 3 reindex jobs queued/).to_stdout
    end
    expect(enqueued_jobs.map { _1["arguments"].first["_aj_globalid"] })
      .to contain_exactly(*[ question, numbered, percent ].map { _1.to_global_id.to_s })
  end
end
