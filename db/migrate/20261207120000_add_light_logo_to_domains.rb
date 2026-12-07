class AddLightLogoToDomains < ActiveRecord::Migration[8.1]
  def change
    add_column :domains, :light_logo, :boolean, default: false, null: false
  end
end
