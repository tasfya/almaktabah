class BookPage < ApplicationRecord
  belongs_to :book
  has_one_attached :image, service: Rails.application.config.public_storage

  validates :number, numericality: { only_integer: true, greater_than_or_equal_to: 1 },
                     uniqueness: { scope: :book_id }
end
