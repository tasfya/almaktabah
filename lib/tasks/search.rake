# Zero-downtime rebuild of the Typesense collections; see TypesenseSearch::Rebuild.
namespace :search do
  desc "Build new collections next to the live ones (aliases unchanged)"
  task build: :environment do
    TypesenseSearch::Rebuild.new.build
  end

  desc "Catch up, verify and point every alias at the newest built collections"
  task swap: :environment do
    TypesenseSearch::Rebuild.new.swap
  end

  desc "Build, then swap"
  task rebuild: :environment do
    rebuild = TypesenseSearch::Rebuild.new
    rebuild.swap(rebuild.build)
  end

  desc "Point every alias back at the collection it replaced"
  task rollback: :environment do
    TypesenseSearch::Rebuild.new.rollback
  end

  desc "Delete the collections the live ones replaced"
  task cleanup: :environment do
    TypesenseSearch::Rebuild.new.cleanup
  end

  desc "Show aliases, schema versions, pending builds and memory"
  task status: :environment do
    TypesenseSearch::Rebuild.new.status
  end

  desc "Put the search synonyms on every live collection (no reindex)"
  task synonyms: :environment do
    TypesenseSearch::Rebuild::MODELS.each do |model|
      TypesenseSearch::Schema.apply_synonyms(TypesenseSearch::Client.instance, model.name)
      puts "#{model.name}: #{TypesenseSearch::Schema::MULTI_WAY_SYNONYMS.flat_map(&:keys).join(', ')}"
    end
  end

  # Search documents hold file URLs. Before keys were escaped, a key with "?",
  # "#" or "%" gave a URL that pointed at another file; reindex those records.
  desc "Reindex records whose file keys hold ?, # or % (dry run unless APPLY=1)"
  task reindex_escaped_urls: :environment do
    apply = ENV["APPLY"] == "1"
    rows = ActiveStorage::Attachment.joins(:blob).where("active_storage_blobs.key GLOB '*[?#%]*'")
      .distinct.pluck(:record_type, :record_id)
      .select { |type, _| type.safe_constantize&.method_defined?(:typesense_index!) }

    rows.group_by(&:first).sort.each do |type, pairs|
      ids = pairs.map(&:last).sort
      puts "#{type}: #{ids.size} (#{ids.join(',')})"
      type.constantize.where(id: ids).find_each { Typesense::TypesenseJob.perform_later(_1, "typesense_index!") } if apply
    end
    puts apply ? "Done: #{rows.size} reindex jobs queued" : "Dry run: #{rows.size} records; APPLY=1 queues their reindex"
  end
end
