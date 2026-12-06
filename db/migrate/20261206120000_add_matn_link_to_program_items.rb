class AddMatnLinkToProgramItems < ActiveRecord::Migration[8.1]
  def change
    add_reference :program_items, :matn_item, foreign_key: { to_table: :program_items }
    add_column :program_items, :matn_page, :integer
  end
end
