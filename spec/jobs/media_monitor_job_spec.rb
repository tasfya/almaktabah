# frozen_string_literal: true

require "rails_helper"

RSpec.describe MediaMonitorJob do
  it "checks a batch and syncs the issue without comments while the first sweep is unfinished" do
    issue = instance_double(MediaMonitor::GithubIssue, sync: nil)
    allow(MediaMonitor::GithubIssue).to receive(:new).and_return(issue)
    allow(MediaMonitor::Run).to receive(:first_sweep_done?).and_return(false)
    stub_const("MediaMonitorJob::CATCH_UP_FOR", 0.seconds)
    lesson = create(:lesson, :without_audio, content: nil)

    described_class.perform_now

    expect(lesson.reload.media_check.status).to eq("broken")
    expect(issue).to have_received(:sync).with(newly_failing: [], outage: nil)
  end

  it "keeps taking batches until the first sweep is done" do
    issue = instance_double(MediaMonitor::GithubIssue, sync: nil)
    allow(MediaMonitor::GithubIssue).to receive(:new).and_return(issue)
    stub_const("MediaMonitor::Run::BATCH", 1)
    lessons = create_list(:lesson, 3, :without_audio, content: nil)

    described_class.perform_now

    expect(MediaCheck.where(record: lessons).count).to eq(3)
    expect(issue).to have_received(:sync).once.with(newly_failing: [], outage: nil)
  end

  it "stops taking batches at a suspected outage" do
    issue = instance_double(MediaMonitor::GithubIssue, sync: nil)
    allow(MediaMonitor::GithubIssue).to receive(:new).and_return(issue)
    allow(MediaMonitor::Run).to receive(:first_sweep_done?).and_return(false)
    run = instance_double(MediaMonitor::Run, call: MediaMonitor::Run::Summary.new(checked: 250, newly_failing: [], outage_count: 60, hidden: [], republished: [], inconclusive: 0))
    allow(MediaMonitor::Run).to receive(:new).and_return(run)

    described_class.perform_now

    expect(run).to have_received(:call).once
    expect(issue).to have_received(:sync).with(newly_failing: [], outage: 60)
  end

  it "takes a single batch once the first sweep is done" do
    issue = instance_double(MediaMonitor::GithubIssue, sync: nil)
    allow(MediaMonitor::GithubIssue).to receive(:new).and_return(issue)
    allow(MediaMonitor::Run).to receive(:first_sweep_done?).and_return(true)
    run = instance_double(MediaMonitor::Run, call: MediaMonitor::Run::Summary.new(checked: 1, newly_failing: [], outage_count: nil, hidden: [], republished: [], inconclusive: 0))
    allow(MediaMonitor::Run).to receive(:new).and_return(run)

    described_class.perform_now

    expect(run).to have_received(:call).once
  end

  it "is scheduled in production" do
    expect(YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "media_monitor", "class")).to eq("MediaMonitorJob")
  end
end
