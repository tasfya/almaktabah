# The gem removes a record that stops being indexable (unpublished) from the
# concrete collection it cached at boot, not from the alias. Once
# search:swap points the alias at a new collection, long-running app and job
# processes would delete from the old one and leave the record searchable, so
# deletes go through the alias like every other write.
#
# The gem aliases delete_document on the model's singleton class, so the
# override has to live there too: include this after `include Typesense`.
module TypesenseAliasDeletes
  extend ActiveSupport::Concern

  included do
    define_singleton_method(:delete_document) do |object_id, _collection|
      typesense_client.collections[send(:typesense_collection_name, typesense_options)].documents[object_id].delete
    end
  end
end
