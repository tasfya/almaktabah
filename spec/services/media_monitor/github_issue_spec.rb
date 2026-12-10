# frozen_string_literal: true

require "rails_helper"

RSpec.describe MediaMonitor::GithubIssue do
  let(:api) { "https://api.github.com/repos/tasfya/almaktabah" }
  let(:report) { MediaMonitor::Report.new }

  def failing_lesson(status: "broken")
    create(:lesson, :without_audio, content: nil).tap do |lesson|
      MediaCheck.create!(record: lesson, status:, failures: 1, first_failed_at: Time.zone.parse("2026-12-01"),
                         last_checked_at: Time.current, problems: [ { "media" => "page", "reason" => "nothing to play" } ])
    end
  end

  def find_returns(issues, by_title: [])
    stub_request(:get, %r{\A#{api}/issues\?}).to_return(status: 200, body: issues.to_json)
    stub_request(:get, %r{\Ahttps://api\.github\.com/search/issues\?}).to_return(status: 200, body: { items: by_title }.to_json)
  end

  before { allow(described_class).to receive(:token).and_return("test-token") }

  it "sends nothing without a token" do
    allow(described_class).to receive(:token).and_return(nil)
    failing_lesson
    described_class.new(report).sync
    expect(a_request(:any, /api\.github\.com/)).not_to have_been_made
  end

  it "opens the issue with the list when there is none yet" do
    lesson = failing_lesson
    find_returns([])
    create_issue = stub_request(:post, "#{api}/issues")
      .with { |req| JSON.parse(req.body).then { _1["labels"] == [ "media-monitor" ] && _1["body"].include?("Lesson #{lesson.id}") } }
      .to_return(status: 201, body: { number: 900, labels: [ { name: "media-monitor" } ] }.to_json)

    described_class.new(report).sync
    expect(create_issue).to have_been_requested
  end

  it "finds its issue by title when the label was removed, instead of opening another" do
    failing_lesson
    find_returns([], by_title: [ { "number" => 900, "title" => described_class::TITLE, "state" => "open", "body" => report.body } ])

    described_class.new(report).sync
    expect(a_request(:post, "#{api}/issues")).not_to have_been_made
  end

  it "fails loudly when GitHub drops the label, so the next run doesn't open another issue unnoticed" do
    failing_lesson
    find_returns([])
    stub_request(:post, "#{api}/issues").to_return(status: 201, body: { number: 900, labels: [] }.to_json)

    expect { described_class.new(report).sync }.to raise_error(described_class::Error, /without the media-monitor label/)
  end

  it "updates the body only when the list changed, and comments on records that started failing" do
    lesson = failing_lesson
    find_returns([ { "number" => 900, "state" => "open", "body" => report.body } ])
    comment = stub_request(:post, "#{api}/issues/900/comments")
      .with { |req| JSON.parse(req.body)["body"].include?("1 records started failing") }
      .to_return(status: 201, body: "{}")

    described_class.new(report).sync(newly_failing: [ lesson.media_check ])
    expect(a_request(:patch, /issues\/900/)).not_to have_been_made
    expect(comment).to have_been_requested
  end

  it "closes the issue when nothing fails any more, and reopens it when something does" do
    find_returns([ { "number" => 900, "state" => "open", "body" => "old" } ])
    close = stub_request(:patch, "#{api}/issues/900").with(body: hash_including("state" => "closed")).to_return(status: 200, body: "{}")
    described_class.new(MediaMonitor::Report.new).sync
    expect(close).to have_been_requested

    failing_lesson
    find_returns([ { "number" => 900, "state" => "closed", "body" => "old" } ])
    reopen = stub_request(:patch, "#{api}/issues/900").with(body: hash_including("state" => "open")).to_return(status: 200, body: "{}")
    described_class.new(MediaMonitor::Report.new).sync
    expect(reopen).to have_been_requested
  end

  it "links each record's public page and its admin page" do
    lesson = failing_lesson
    create(:domain, name: Domain::ILM_NAME, host: "3ilm.org")
    line = report.table_line(report.rows.first)

    expect(line).to include("(https://3ilm.org/avo/resources/lessons/#{lesson.id})")
    expect(line).to include("[page](https://3ilm.org#{Rails.application.routes.url_helpers.series_lesson_path(lesson.scholar, lesson.series, lesson)})")
  end

  it "leaves out records unpublished by a human" do
    lesson = failing_lesson
    lesson.update!(published: false)
    expect(report.rows).to be_empty
  end

  it "says what report-only mode would do" do
    failing_lesson.media_check.update!(failures: 2)
    expect(report.body).to include("report-only").and include("would be unpublished")
  end
end
