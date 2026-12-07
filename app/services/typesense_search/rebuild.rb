# frozen_string_literal: true

module TypesenseSearch
  # Rebuilds the search collections without downtime, with a rollback.
  #
  # `build` creates a new timestamped collection per model from the current
  # model definitions while the aliases keep serving the old ones. `swap`
  # first re-syncs records changed or removed since the build started, checks
  # every count, then points all six aliases at the new collections back to
  # back (the union search needs them on the same schema). The old collections
  # stay: `rollback` points the aliases back, `cleanup` deletes them once the
  # new ones are confirmed.
  #
  # Unlike the gem's `reindex`, this checks every import line, swaps all
  # aliases together and never deletes the collection it replaces.
  class Rebuild
    MODELS = [ Book, Article, Lecture, Series, Fatwa, News ].freeze
    BATCH_SIZE = 200

    class Error < StandardError; end

    def initialize(client: self.class.client, out: $stdout)
      @client = client
      @out = out
    end

    # A client for long imports: lecture batches carry whole transcripts and
    # exceed the app's 2s request timeout.
    def self.client
      ::Typesense::Client.new(::Typesense.configuration.merge(connection_timeout_seconds: 120, num_retries: 1))
    end

    # A failed build deletes what it created, so a retry doesn't stack
    # partial collections in Typesense's memory.
    def build
      started = Time.current
      log memory
      names = []
      MODELS.each do |model|
        name = "#{model.name}_#{started.to_i}_v#{Schema::VERSION}"
        names << name
        elapsed = measure { build_collection(model, name, started) }
        log "#{name}: #{document_count(name)} documents in #{elapsed.round(1)}s"
      end
      log "build: #{(Time.current - started).round(1)}s, #{memory}"
      names
    rescue StandardError
      names.each { |name| delete_quietly(name) }
      raise
    end

    def swap(names = pending_builds)
      raise Error, "need one built collection per model, found #{names.inspect}" unless names.size == MODELS.size

      MODELS.zip(names).each do |model, name|
        catch_up(model, name)
        verify(model, name)
      end
      swapping = Time.current
      MODELS.zip(names).each do |model, name|
        @client.aliases.upsert(model.name, { "collection_name" => name })
        log "#{model.name} -> #{name}"
      end
      # Writes made while verifying still went to the old collections. The
      # aliases have moved by now: a failure here leaves the swap in place.
      log "aliases moved; catching up writes made during the swap"
      MODELS.zip(names).each { |model, name| catch_up(model, name, since: swapping) }
      reset_model_caches
    end

    # Models whose alias still points at a collection from before this schema
    # (a swap that stopped halfway) are left as they are.
    def rollback
      swapped = MODELS.select { |model| metadata(model.name)["schema_version"].to_i >= Schema::VERSION }
      raise Error, "nothing to roll back" if swapped.empty?

      targets = swapped.to_h { |model| [ model, metadata(model.name)["previous"] ] }
      missing = targets.select { |_, previous| previous.blank? || !collection?(previous) }.keys
      raise Error, "no previous collection kept for #{missing.map(&:name).join(', ')}" if missing.any?

      targets.each do |model, previous|
        @client.aliases.upsert(model.name, { "collection_name" => previous })
        log "#{model.name} -> #{previous}"
      end
      reset_model_caches
    end

    # Deletes the collections the current ones replaced.
    def cleanup
      aliased = aliases.values
      MODELS.each do |model|
        previous = metadata(model.name)["previous"]
        next if previous.blank? || aliased.include?(previous) || !collection?(previous)

        @client.collections[previous].delete
        log "deleted #{previous}"
      end
    end

    def status
      MODELS.each do |model|
        current = aliases[model.name]
        meta = metadata(model.name)
        log "#{model.name} -> #{current} (#{document_count(current)} docs, schema v#{meta['schema_version'] || 1}, previous #{meta['previous'] || '-'})"
      end
      log "built, not live: #{pending_builds.join(', ').presence || '-'}"
      log memory
    end

    private

    def build_collection(model, name, started)
      settings = model.typesense_settings
      schema = {
        "name" => name,
        "fields" => settings.get_setting(:predefined_fields),
        "symbols_to_index" => settings.get_setting(:symbols_to_index),
        "token_separators" => settings.get_setting(:token_separators),
        "metadata" => Schema::METADATA.merge("previous" => aliases[model.name], "built_at" => started.to_i)
      }.compact
      @client.collections.create(schema)
      Schema.apply_synonyms(@client, name)

      model.find_in_batches(batch_size: BATCH_SIZE) do |group|
        import(model, name, group.select { |record| indexable?(model, record) })
      end
    end

    # Records saved or deleted while the build ran reached the old collection
    # only (the alias still pointed there).
    def catch_up(model, name, since: nil)
      since ||= Time.zone.at(@client.collections[name].retrieve.dig("metadata", "built_at").to_i)
      changed = model.where(updated_at: since..).to_a
      import(model, name, changed.select { |record| indexable?(model, record) })
      stale = changed.reject { |record| indexable?(model, record) }.map { |record| record.id.to_s }

      indexed = exported_ids(name)
      expected = indexable_ids(model)
      stale |= (indexed - expected)
      stale.each_slice(100) { |ids| @client.collections[name].documents.delete(filter_by: "id:[#{ids.join(',')}]") }
      log "#{name}: caught up #{changed.size} changed, removed #{stale.size}" if changed.any? || stale.any?
    end

    def verify(model, name)
      expected = indexable_ids(model).size
      actual = document_count(name)
      raise Error, "#{name} has #{actual} documents, expected #{expected}" unless actual == expected
    end

    def import(model, name, records)
      return if records.empty?

      jsonl = records.map do |record|
        model.typesense_settings.get_attributes(record).merge("id" => record.id.to_s).to_json
      end.join("\n")
      results = @client.collections[name].documents.import(jsonl, action: "upsert")
      failures = import_results(results).each_with_index.reject { |line, _| line["success"] }
      return if failures.empty?

      ids = failures.map { |_, index| records[index].id }
      raise Error, "#{name}: #{failures.size} documents rejected (ids #{ids.first(20).join(', ')}), first: #{failures.first.first}"
    end

    # The client answers a JSONL string with a JSONL string, one line per document.
    def import_results(results)
      results.is_a?(String) ? results.split("\n").map { |line| JSON.parse(line) } : Array(results)
    end

    def indexable?(model, record)
      model.send(:typesense_indexable?, record, model.typesense_options)
    end

    def indexable_ids(model)
      ids = []
      model.find_each(batch_size: 1000) { |record| ids << record.id.to_s if indexable?(model, record) }
      ids
    end

    def exported_ids(name)
      @client.collections[name].documents.export(include_fields: "id").to_s.split("\n").map { |line| JSON.parse(line)["id"] }
    end

    # The newest built collection per model that no alias points at yet.
    def pending_builds
      aliased = aliases.values
      MODELS.filter_map do |model|
        collections.map { |c| c["name"] }
                   .select { |n| n.start_with?("#{model.name}_") && n.end_with?("_v#{Schema::VERSION}") && !aliased.include?(n) }
                   .max
      end
    end

    def reset_model_caches
      MODELS.each { |model| model.instance_variable_set(:@typesense_indexes, {}) }
      Schema.reset!
    end

    def aliases
      Array(@client.aliases.retrieve["aliases"]).to_h { |a| [ a["name"], a["collection_name"] ] }
    end

    def collections
      Array(@client.collections.retrieve)
    end

    def collection?(name)
      collections.any? { |c| c["name"] == name }
    end

    def metadata(name)
      @client.collections[name].retrieve["metadata"] || {}
    rescue ::Typesense::Error::ObjectNotFound
      {}
    end

    def delete_quietly(name)
      @client.collections[name].delete
      log "deleted partial #{name}"
    rescue ::Typesense::Error::ObjectNotFound
      nil
    end

    def document_count(name)
      @client.collections[name].retrieve["num_documents"]
    end

    def memory
      metrics = @client.metrics.retrieve
      mb = ->(key) { (metrics[key].to_i / 1.megabyte.to_f).round }
      "typesense memory: active #{mb.call('typesense_memory_active_bytes')} MB, resident #{mb.call('typesense_memory_resident_bytes')} MB"
    end

    def measure
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    end

    def log(message)
      @out.puts(message)
    end
  end
end
