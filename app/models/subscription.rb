class Subscription < ApplicationRecord
  belongs_to :user

  # status: active, canceled, past_due, incomplete, incomplete_expired, unpaid
  STATUSES = %w[active canceled past_due incomplete incomplete_expired unpaid trialing paused].freeze

  validates :status, inclusion: { in: STATUSES }
  validates :plan, presence: true
  validates :stripe_subscription_id, uniqueness: true, allow_nil: true

  scope :active, -> { where(status: "active") }
end
