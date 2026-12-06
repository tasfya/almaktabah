class CreateBookPages < ActiveRecord::Migration[8.1]
  def change
    create_table :book_pages do |t|
      t.references :book, null: false, foreign_key: true, index: false
      t.integer :number, null: false
      t.string :source_checksum, null: false
      t.timestamps
    end
    add_index :book_pages, [ :book_id, :number ], unique: true
  end
end
