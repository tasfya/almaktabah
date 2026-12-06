class CreateLessonPositions < ActiveRecord::Migration[8.1]
  def change
    create_table :lesson_positions do |t|
      t.references :enrollment, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :program_item, null: false, foreign_key: { on_delete: :cascade }
      t.integer :seconds, null: false, default: 0
      t.timestamps
    end
    add_index :lesson_positions, [ :enrollment_id, :program_item_id ], unique: true
  end
end
