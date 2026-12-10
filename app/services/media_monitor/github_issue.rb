# frozen_string_literal: true

require "net/http"

module MediaMonitor
  # Keeps one GitHub issue (label LABEL) in step with the report: the body
  # holds the current list, a comment names records that started failing (the
  # only thing that notifies anyone), and the issue closes when the list is
  # empty and reopens when it isn't.
  #
  # Needs MEDIA_MONITOR_GITHUB_TOKEN: a fine-grained token with Issues
  # read/write on the repository. Without it, nothing is sent.
  class GithubIssue
    REPO = "tasfya/almaktabah"
    LABEL = "media-monitor"
    TITLE = "Media monitor: published records whose media doesn't play"
    MAX_COMMENT_ROWS = 50

    class Error < StandardError; end

    def self.configured? = token.present?
    def self.token = ENV["MEDIA_MONITOR_GITHUB_TOKEN"]

    def initialize(report)
      @report = report
    end

    def sync(newly_failing: [], outage: nil)
      return unless self.class.configured?

      issue = find_issue
      body = @report.body
      empty = @report.rows.empty?

      if issue.nil?
        return if empty

        issue = request(:post, "/repos/#{REPO}/issues", title: TITLE, body:, labels: [ LABEL ])
        # The issue is found again by its label; without it each run would open another.
        raise Error, "Issue ##{issue["number"]} was created without the #{LABEL} label" unless issue["labels"].to_a.any? { _1["name"] == LABEL }
      else
        changes = {}
        changes[:body] = body if issue["body"] != body
        changes[:state] = empty ? "closed" : "open" if issue["state"] != (empty ? "closed" : "open")
        request(:patch, "/repos/#{REPO}/issues/#{issue["number"]}", **changes) if changes.any?
      end

      comment = comment_for(newly_failing, outage)
      request(:post, "/repos/#{REPO}/issues/#{issue["number"]}/comments", body: comment) if comment
    end

    private

    def comment_for(newly_failing, outage)
      lines = []
      lines << "**Suspected outage:** #{outage} records that worked at their last check failed in one run. Nothing was recorded for them and nothing was hidden." if outage
      rows = @report.rows.select { |row| newly_failing.any? { _1.id == row.check.id } }
      if rows.any?
        lines << "#{rows.size} records started failing:" << "" << "| Record | Page | What failed | Since | State |" << "|---|---|---|---|---|"
        lines.concat(rows.first(MAX_COMMENT_ROWS).map { @report.table_line(_1) })
        lines << "" << "…and #{rows.size - MAX_COMMENT_ROWS} more (see the list above)." if rows.size > MAX_COMMENT_ROWS
      end
      lines.join("\n").presence
    end

    # By label, or by title if someone removed the label.
    def find_issue
      issues = request(:get, "/repos/#{REPO}/issues?#{{ labels: LABEL, state: "all", per_page: 1, sort: "created", direction: "desc" }.to_query}")
      issues.find { _1["pull_request"].nil? } || find_by_title
    end

    def find_by_title
      query = %(repo:#{REPO} is:issue in:title "#{TITLE}")
      found = request(:get, "/search/issues?#{{ q: query, sort: "created", order: "desc", per_page: 5 }.to_query}")
      found["items"].to_a.find { _1["title"] == TITLE }
    end

    def request(verb, path, **payload)
      uri = URI("https://api.github.com#{path}")
      klass = { get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch }.fetch(verb)
      req = klass.new(uri)
      req["Authorization"] = "Bearer #{self.class.token}"
      req["Accept"] = "application/vnd.github+json"
      req["X-GitHub-Api-Version"] = "2022-11-28"
      if verb != :get
        req["Content-Type"] = "application/json"
        req.body = payload.to_json
      end
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 30) { _1.request(req) }
      raise Error, "GitHub #{verb.upcase} #{path}: #{response.code} #{response.body.to_s.truncate(300)}" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    end
  end
end
