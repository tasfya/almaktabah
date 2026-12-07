namespace :domains do
  desc "Show a site's logo in white on its dark header and footer. " \
       "Usage: HOST=fawzan.3ilm.org rake domains:light_logo (dry run unless DRY_RUN=0; LIGHT=0 turns it off)"
  task light_logo: :environment do
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    light = ENV.fetch("LIGHT", "1") != "0"
    domain = Domain.find_by!(host: ENV.fetch("HOST"))

    ActiveRecord::Base.transaction do
      puts "#{domain.host}: light_logo #{domain.light_logo} -> #{light}"
      domain.update!(light_logo: light)
      if dry_run
        puts "Dry run: rolled back. DRY_RUN=0 applies."
        raise ActiveRecord::Rollback
      end
      puts "Applied."
    end
  end

  desc "Delete domain assignments whose record no longer exists. Dry run unless DRY_RUN=0."
  task prune_orphan_assignments: :environment do
    dry_run = ENV.fetch("DRY_RUN", "1") != "0"
    hosts = Domain.pluck(:id, :host).to_h
    total = 0

    ActiveRecord::Base.transaction do
      DomainAssignment.distinct.order(:assignable_type).pluck(:assignable_type).each do |type|
        model = type.safe_constantize
        unless model.is_a?(Class) && model < ActiveRecord::Base
          puts "#{type}: unknown type, #{DomainAssignment.where(assignable_type: type).count} rows left alone"
          next
        end

        orphans = DomainAssignment.where(assignable_type: type).where.not(assignable_id: model.unscoped.select(:id))
        orphans.group(:domain_id).order(:domain_id).count.each do |domain_id, count|
          puts format("%-10s %-30s %7d", type, hosts.fetch(domain_id, "domain #{domain_id}"), count)
        end
        total += orphans.in_batches(of: 1000).delete_all
      end
      puts "#{total} orphan assignments#{dry_run ? " would be deleted" : " deleted"}."

      if dry_run
        puts "Dry run: rolled back. DRY_RUN=0 applies."
        raise ActiveRecord::Rollback
      end
    end
  end
end
