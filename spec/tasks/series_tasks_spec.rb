require "rails_helper"
require "rake"

RSpec.describe "series:unlist_empty", type: :task do
  let(:task) { Rake::Task["series:unlist_empty"] }
  let!(:empty) { create(:series, published: true, published_at: 1.day.ago) }
  let!(:listed) { create(:series, published: true, published_at: 1.day.ago) }

  before :all do
    Rake.application.rake_require "tasks/series"
    Rake::Task.define_task(:environment)
  end

  before do
    create(:lesson, series: listed, published: true, published_at: 1.day.ago)
    create(:lesson, series: empty, published: false)
    task.reenable
  end

  def run(dry_run)
    previous = ENV["DRY_RUN"]
    ENV["DRY_RUN"] = dry_run
    output = StringIO.new
    original = $stdout
    $stdout = output
    task.invoke
    output.string
  ensure
    $stdout = original
    ENV["DRY_RUN"] = previous
  end

  it "lists the empty series and leaves search alone on a dry run" do
    expect(Series).not_to receive(:typesense_index!)

    expect(run(nil)).to include("1 published series", empty.title)
  end

  it "reindexes only the empty series, which drops them from search" do
    expect(Series).to receive(:typesense_index!).with(empty).once

    run("0")
  end
end
