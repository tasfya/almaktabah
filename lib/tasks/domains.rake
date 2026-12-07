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
end
