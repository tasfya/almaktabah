class CreateMediaChecks < ActiveRecord::Migration[8.1]
  def change
    create_table :media_checks do |t|
      t.references :record, polymorphic: true, null: false, index: { unique: true }
      t.string :status
      t.json :problems, null: false, default: []
      t.integer :failures, null: false, default: 0
      t.datetime :first_failed_at
      t.datetime :last_checked_at
      t.bigint :decoded_blob_id
      t.datetime :hidden_at
      t.datetime :original_published_at
      t.timestamps
    end
    add_index :media_checks, :last_checked_at
    add_index :media_checks, :status

    add_column :lessons, :youtube_hidden_at, :datetime
    add_column :lectures, :youtube_hidden_at, :datetime
  end
end
