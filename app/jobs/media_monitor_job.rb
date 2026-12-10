# Checks a batch of published records for media that doesn't play, hides
# what stays broken (when MEDIA_MONITOR_AUTO_HIDE=1) and updates the
# monitor's GitHub issue. See MediaMonitor::Run.
class MediaMonitorJob < ApplicationJob
  queue_as :low
  limits_concurrency to: 1, key: "media_monitor", duration: 3.hours

  def perform
    summary = MediaMonitor::Run.new.call
    Rails.logger.info "[MediaMonitor] checked #{summary.checked}, newly failing #{summary.newly_failing.size}, " \
                      "hidden #{summary.hidden.size}, republished #{summary.republished.size}, " \
                      "inconclusive #{summary.inconclusive}#{", suspected outage" if summary.outage}"

    # The first sweep finds the whole backlog: list it in the issue body
    # without a comment (and a notification) per batch.
    newly_failing = MediaMonitor::Run.first_sweep_done? ? summary.newly_failing : []
    MediaMonitor::GithubIssue.new(MediaMonitor::Report.new).sync(newly_failing:, outage: summary.outage_count)
  end
end
