# Where a learner stopped in a lesson's audio, so the next play resumes there.
class LessonPosition < ApplicationRecord
  MAX_SECONDS = 24 * 60 * 60

  belongs_to :enrollment
  belongs_to :program_item

  validates :seconds, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: MAX_SECONDS }
  validates :program_item_id, uniqueness: { scope: :enrollment_id }
end
