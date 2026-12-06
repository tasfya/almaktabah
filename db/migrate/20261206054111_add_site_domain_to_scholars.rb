class AddSiteDomainToScholars < ActiveRecord::Migration[8.1]
  # A plain column: adding a foreign key makes SQLite rebuild the live
  # scholars table; Domain nullifies it on destroy instead.
  def change
    add_column :scholars, :site_domain_id, :integer
    add_index :scholars, :site_domain_id
  end
end
