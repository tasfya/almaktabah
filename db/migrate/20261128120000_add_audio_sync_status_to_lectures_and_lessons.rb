class AddAudioSyncStatusToLecturesAndLessons < ActiveRecord::Migration[8.0]
  def change
    add_column :lectures, :audio_sync_status, :integer
    add_column :lessons, :audio_sync_status, :integer

    add_index :lectures, :audio_sync_status
    add_index :lessons, :audio_sync_status
  end
end
