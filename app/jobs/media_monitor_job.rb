# Checks a batch of published records for media that doesn't play, hides
# what stays broken (when MEDIA_MONITOR_AUTO_HIDE=1) and updates the
# monitor's GitHub issue. See MediaMonitor::Run.
class MediaMonitorJob < ApplicationJob
  queue_as :low
  limits_concurrency to: 1, key: "media_monitor", duration: 3.hours

  # Until every published record has been checked once, a run keeps taking
  # batches for this long instead of one, so the backlog clears in hours
  # rather than days. It stays under the 10-minute schedule.
  CATCH_UP_FOR = 7.minutes

  def perform
    sweep_done = MediaMonitor::Run.first_sweep_done?
    deadline = CATCH_UP_FOR.from_now
    summaries = [ run_batch ]
    summaries << run_batch while catching_up?(summaries.last, deadline)

    # The first sweep finds the whole backlog: list it in the issue body
    # without a comment (and a notification) per batch.
    newly_failing = sweep_done ? summaries.flat_map(&:newly_failing) : []
    outage = summaries.filter_map(&:outage_count).max
    MediaMonitor::GithubIssue.new(MediaMonitor::Report.new).sync(newly_failing:, outage:)
  end

  private

  # Stops at a suspected outage: never-checked records aren't covered by the
  # safety stop, so more batches would record false failures.
  def catching_up?(last, deadline)
    last.checked.positive? && !last.outage && Time.current < deadline && !MediaMonitor::Run.first_sweep_done?
  end

  def run_batch
    summary = MediaMonitor::Run.new.call
    Rails.logger.info "[MediaMonitor] checked #{summary.checked}, newly failing #{summary.newly_failing.size}, " \
                      "hidden #{summary.hidden.size}, republished #{summary.republished.size}, " \
                      "inconclusive #{summary.inconclusive}#{", suspected outage" if summary.outage}"
    summary
  end
end
