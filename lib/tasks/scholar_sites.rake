namespace :scholar_sites do
  desc "Make each scholar site list exactly its scholars' records. Dry run unless DRY_RUN=0. " \
       "LINKS=host=scholar_id,... first sets those scholars' site_domain; HOSTS=a,b limits the sites. " \
       "REINDEX_FROM=<log> only reindexes the records of an earlier run's log."
  task sync: :environment do
    reindex = lambda do |log_path|
      JSON.parse(File.read(log_path)).each do |entry|
        next unless entry["changes"]

        changes = entry["changes"].transform_values { |change| change.transform_keys(&:to_sym) }
        ScholarSite.new(Domain.find(entry["domain_id"])).reindex(changes)
      end
      puts "Reindexed the records in #{log_path}."
    end

    next reindex.call(ENV["REINDEX_FROM"]) if ENV["REINDEX_FROM"].present?

    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    hosts = ENV["HOSTS"].to_s.split(",").map(&:strip).reject(&:empty?)
    links = ENV["LINKS"].to_s.split(",").map { |pair| pair.strip.split("=", 2) }
    log = []
    log_path = nil

    ActiveRecord::Base.transaction do
      links.each do |host, scholar_id|
        domain = Domain.find_by!(host: host)
        scholar = Scholar.find(scholar_id)
        puts "link #{scholar.id} #{scholar.full_name} → #{host} (site_domain was #{scholar.site_domain_id.inspect})"
        log << { "link" => { "scholar_id" => scholar.id, "site_domain_id_was" => scholar.site_domain_id, "site_domain_id" => domain.id } }
        scholar.update_columns(site_domain_id: domain.id)
      end

      sites = ScholarSite.all
      sites = sites.select { |site| hosts.include?(site.domain.host) } if hosts.any?
      sites.each do |site|
        changes = site.plan
        before = site.published_counts
        site.apply!(changes)
        after = site.published_counts
        puts "== #{site.domain.id} #{site.domain.host} scholars #{site.scholar_ids.join(",")}"
        changes.each do |type, change|
          next if change[:add].empty? && change[:remove].empty?

          puts format("  %-8s +%-6d -%-6d published %d → %d", type, change[:add].size, change[:remove].size, before[type], after[type])
        end
        log << { "domain_id" => site.domain.id, "changes" => changes }
      end

      raise ActiveRecord::Rollback if dry_run

      # Written before the commit: it is the undo list for the removed rows
      # and the input of REINDEX_FROM if reindexing fails.
      log_path = Rails.root.join("storage", "scholar_sites_sync_#{Time.current.strftime("%Y%m%d%H%M%S")}.json")
      File.write(log_path, JSON.generate(log))
    end

    if dry_run
      puts "Dry run: rolled back, nothing reindexed. DRY_RUN=0 applies."
    else
      puts "Committed. Changes logged in #{log_path}."
      begin
        reindex.call(log_path)
      rescue StandardError => e
        abort "Reindex failed (#{e.class}: #{e.message}). The DB is committed; retry with REINDEX_FROM=#{log_path}"
      end
    end
  end

  desc "Read-only: every scholar site lists only its scholars and more than 0 records (DB and search). Exits 1 on a problem."
  task check: :environment do
    failed = false
    ScholarSite.all.each do |site|
      indexed = site.indexed_counts
      problems = site.problems(indexed_scholar_counts: indexed[:scholars])
      failed ||= problems.any?
      puts "#{problems.any? ? "FAIL" : "ok  "} #{site.domain.host} scholars #{site.scholar_ids.join(",")} " \
           "search #{indexed[:content_types].sort.map { |type, count| "#{type}=#{count}" }.join(" ")}"
      problems.each { |problem| puts "       #{problem}" }
    end
    exit 1 if failed
  end
end
