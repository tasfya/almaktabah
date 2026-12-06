class ProgramItem < ApplicationRecord
  REFERENCES = %i[lesson book exam].freeze

  belongs_to :program, inverse_of: :program_items
  attr_readonly :program_id
  belongs_to :lesson, optional: true
  belongs_to :book, optional: true
  belongs_to :exam, optional: true
  belongs_to :matn_item, class_name: "ProgramItem", optional: true, inverse_of: :matn_lessons
  has_many :matn_lessons, class_name: "ProgramItem", foreign_key: :matn_item_id, inverse_of: :matn_item
  has_many :cohort_slots, dependent: :destroy
  has_many :lesson_completions, dependent: :restrict_with_error
  has_many :lesson_positions, dependent: :delete_all

  enum :kind, { lesson: 0, book: 1, exam: 2 }

  validates :kind, presence: true
  validates :position, presence: true, uniqueness: { scope: :program_id }
  validate :reference_matches_kind
  validate :exam_of_same_program
  validate :matn_item_is_visible_book_of_program
  validates :matn_page, numericality: { only_integer: true, greater_than_or_equal_to: 1 }, allow_nil: true
  validates :matn_page, absence: true, unless: :matn_item

  before_destroy { matn_lessons.update_all(matn_item_id: nil, matn_page: nil) }

  def display_title
    title_override.presence || (lesson || book || exam)&.title
  end

  # The book a lesson is read from. Nil once its item is hidden, so a matn
  # later turned into a hidden book is never offered to learners.
  def matn_book
    matn_item.book if matn_item && !matn_item.hidden?
  end

  private

  def matn_item_is_visible_book_of_program
    return unless matn_item

    return errors.add(:matn_item, :present) unless lesson?

    errors.add(:matn_item, :invalid) unless matn_item.book? && !matn_item.hidden? && matn_item.program_id == program_id
  end

  def exam_of_same_program
    errors.add(:exam, :invalid) if exam && exam.program_id != program_id
  end

  def reference_matches_kind
    REFERENCES.each do |reference|
      present = public_send(reference).present?
      if reference.to_s == kind
        errors.add(reference, :blank) unless present
      elsif present
        errors.add(:"#{reference}_id", :present)
      end
    end
  end
end
