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
end
