# frozen_string_literal: true

require "rails_helper"

RSpec.describe MediaMonitorJob do
  it "checks a batch and syncs the issue without comments while the first sweep is unfinished" do
    issue = instance_double(MediaMonitor::GithubIssue, sync: nil)
    allow(MediaMonitor::GithubIssue).to receive(:new).and_return(issue)
    allow(MediaMonitor::Run).to receive(:first_sweep_done?).and_return(false)
    lesson = create(:lesson, :without_audio, content: nil)

    described_class.perform_now

    expect(lesson.reload.media_check.status).to eq("broken")
    expect(issue).to have_received(:sync).with(newly_failing: [], outage: nil)
  end

  it "is scheduled in production" do
    expect(YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "media_monitor", "class")).to eq("MediaMonitorJob")
  end
end
