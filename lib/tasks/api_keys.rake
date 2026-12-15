namespace :api_keys do
  desc "Create a contributor's key to the transcription API and print it, once: api_keys:create[mohammed]"
  task :create, [ :name ] => :environment do |_, args|
    puts ApiKey.issue!(args.fetch(:name))
  end

  desc "List the contributors' API keys"
  task list: :environment do
    ApiKey.order(:id).each do |key|
      state = key.revoked_at ? "revoked #{key.revoked_at.to_date}" : "active"
      puts "#{key.name}: #{state}, created #{key.created_at.to_date}, last used #{key.last_used_at&.to_fs(:db) || 'never'}"
    end
  end

  desc "Revoke a contributor's API key: api_keys:revoke[mohammed]"
  task :revoke, [ :name ] => :environment do |_, args|
    ApiKey.find_by!(name: args.fetch(:name)).revoke!
    puts "#{args[:name]}: revoked"
  end
end
