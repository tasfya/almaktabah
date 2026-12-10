# frozen_string_literal: true

module MediaMonitor
  # One pass of the media monitor over a batch of records.
  #
  # Batch, in order: failing or monitor-hidden records due for a recheck,
  # changed records, then never-checked records and those checked longest ago.
  # Once every record has been checked, the stalest share (at least 100)
  # is records that worked last time, which is what the safety stop compares
  # against.
  #
  # Acting is off unless MEDIA_MONITOR_AUTO_HIDE=1 (report-only otherwise):
  # - nothing on the page plays at 2 checks in a row: unpublish the record;
  # - its YouTube video is unavailable at 2 checks in a row: hide the embed;
  # - something plays again: republish (only what the monitor unpublished,
  #   with its original published_at) and show the embed again.
  # Safety stop: when more than OUTAGE_THRESHOLD records that worked at their
  # last check fail now, the run looks like a storage or YouTube outage. It
  # records nothing for them and acts on nothing.
  class Run
    MODELS = [ Lesson, Lecture, Fatwa ].freeze
    BATCH = 250
    DUE_MAX = 75
    CHANGED_MAX = 75
    RECHECK_FAILING_AFTER = 1.hour
    OUTAGE_THRESHOLD = 50

    Summary = Data.define(:checked, :newly_failing, :outage_count, :hidden, :republished, :inconclusive) do
      def outage = outage_count.present?
    end

    def self.auto_hide? = ENV["MEDIA_MONITOR_AUTO_HIDE"] == "1"

    def self.first_sweep_done?
      MODELS.none? { |model| model.unscoped.where(published: true).where.missing(:media_check).exists? }
    end

    def initialize(auto_hide: self.class.auto_hide?, batch: BATCH)
      @auto_hide = auto_hide
      @batch = batch
    end

    def call
      records = pick
      checks = MediaCheck.where(record: records).index_by { [ _1.record_type, _1.record_id ] }
      results = records.map do |record|
        check = checks[[ record.class.name, record.id ]] || MediaCheck.new(record:)
        [ record, check, Check.call(record, decoded_blob_id: check.decoded_blob_id) ]
      end

      regressed = results.count { |_, check, result| check.status == "ok" && result.status.in?(%w[partial broken]) }
      outage = regressed > OUTAGE_THRESHOLD
      Rails.logger.warn("[MediaMonitor] #{regressed} records that worked fail now: suspected outage, nothing recorded or hidden") if outage

      summary = { checked: results.size, newly_failing: [], outage_count: (regressed if outage), hidden: [], republished: [], inconclusive: 0 }
      now = Time.current
      results.each do |record, check, result|
        summary[:inconclusive] += 1 if result.status.nil?
        next if outage && check.status == "ok" && result.status.in?(%w[partial broken])

        previous = { status: check.status, youtube_broken: check.problems.any? { _1["media"] == "youtube" } }
        summary[:newly_failing] << check if record_result(check, result, now)
        next if outage || !@auto_hide

        act(record, check, result, previous, summary, now)
      end
      Summary.new(**summary)
    end

    private

    # Returns true when the record starts failing with this check.
    def record_result(check, result, now)
      check.decoded_blob_id = result.decoded_blob_id
      check.last_checked_at = now
      status = result.status || (result.playable? ? "ok" : nil)
      started = false
      if status.in?(%w[partial broken])
        started = !check.failing?
        check.first_failed_at = now if started
        check.failures += 1
        check.status = status
        check.problems = result.problems
      elsif status == "ok"
        check.assign_attributes(status: "ok", failures: 0, first_failed_at: nil, problems: [])
      end
      check.save!
      started
    end

    # Two checks in a row: the previous one and this one.
    def act(record, check, result, previous, summary, now)
      if result.status == "broken" && previous[:status] == "broken" && record.published?
        hide(record, check, now)
        summary[:hidden] << check
      elsif result.playable? && check.hidden_at && !record.published?
        republish(record, check)
        summary[:republished] << check
      end

      return unless record.has_attribute?(:youtube_hidden_at)

      if result.youtube_outcome == :broken && previous[:youtube_broken] && record.youtube_hidden_at.nil?
        record.update_column(:youtube_hidden_at, now)
      elsif result.youtube_outcome == :ok && record.youtube_hidden_at
        record.update_column(:youtube_hidden_at, nil)
      end
    end

    # Through save, not update_column: the search index and the series listing
    # follow the published flag in callbacks. Validations are skipped because
    # only the flag changes, and an old record failing a newer rule must still
    # be hidden.
    def hide(record, check, now)
      MediaCheck.transaction do
        check.update!(hidden_at: now, original_published_at: record.published_at)
        toggle(record, published: false)
      end
    end

    def republish(record, check)
      MediaCheck.transaction do
        toggle(record, published: true, published_at: check.original_published_at)
        check.update!(hidden_at: nil, original_published_at: nil)
      end
    end

    def toggle(record, **attributes)
      record.assign_attributes(attributes)
      record.media_monitor_toggling = true
      record.save!(validate: false)
    ensure
      record.media_monitor_toggling = false
    end

    def pick
      picked = due
      picked += changed(CHANGED_MAX).reject { picked.include?(_1) }
      picked + stale(@batch - picked.size).reject { picked.include?(_1) }
    end

    def due
      MediaCheck.where("status IN ('partial', 'broken') OR hidden_at IS NOT NULL")
                .where(last_checked_at: ...RECHECK_FAILING_AFTER.ago)
                .order(:last_checked_at).limit(DUE_MAX).includes(:record)
                .filter_map(&:record).select { in_scope?(_1) }
    end

    # Attaching or replacing a file touches the record.
    def changed(limit)
      MODELS.flat_map do |model|
        in_scope(model).joins(:media_check)
                       .where("#{model.table_name}.updated_at > media_checks.last_checked_at")
                       .limit(limit).to_a
      end.first(limit)
    end

    # Never-checked records first (new ones, and the first sweep), then the
    # ones checked longest ago.
    def stale(limit)
      return [] if limit <= 0

      MODELS.flat_map do |model|
        in_scope(model).eager_load(:media_check)
                       .order(Arel.sql("media_checks.last_checked_at IS NOT NULL, media_checks.last_checked_at"))
                       .limit(limit).to_a
      end.sort_by { [ _1.media_check ? 1 : 0, _1.media_check&.last_checked_at.to_i ] }.first(limit)
    end

    # Published records, and those the monitor unpublished itself.
    def in_scope(model)
      hidden = MediaCheck.where(record_type: model.name).where.not(hidden_at: nil).select(:record_id)
      model.unscoped.where(published: true).or(model.unscoped.where(id: hidden))
    end

    def in_scope?(record)
      record.published? || record.media_check&.hidden_at.present?
    end
  end
end
