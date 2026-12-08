class AddDuplicateOfToLessons < ActiveRecord::Migration[8.1]
  def change
    add_reference :lessons, :duplicate_of, foreign_key: { to_table: :lessons }, index: true
  end
end
