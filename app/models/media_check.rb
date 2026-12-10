# What the media monitor last found on a published record's page, and what
# it did about it. hidden_at is set only when the monitor itself unpublished
# the record; it is the one licence to republish it.
class MediaCheck < ApplicationRecord
  STATUSES = %w[ok partial broken].freeze

  belongs_to :record, polymorphic: true

  validates :status, inclusion: { in: STATUSES }, allow_nil: true

  scope :failing, -> { where(status: %w[partial broken]) }

  def failing?
    status.in?(%w[partial broken])
  end
end
