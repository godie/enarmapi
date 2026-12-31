class Flashcard < ApplicationRecord
  belongs_to :category, optional: true
  belongs_to :user, optional: true # Creator

  has_many :user_flashcards, dependent: :destroy
  has_many :users, through: :user_flashcards

  # status: pending, published, deleted, waiting_approval, not_approved
  STATUSES = %w[pending published deleted waiting_approval not_approved].freeze
  AUTHOR_VISIBLE_STATUSES = %w[published waiting_approval pending].freeze
  MAX_PENDING_PER_USER = 50
  MAX_TEXT_LENGTH = 2000
  MAX_TAGS_LENGTH = 255

  validates :front, :back, presence: true
  validates :front, length: { maximum: MAX_TEXT_LENGTH }, if: -> { new_record? || will_save_change_to_front? }
  validates :back, length: { maximum: MAX_TEXT_LENGTH }, if: -> { new_record? || will_save_change_to_back? }
  validates :tags, length: { maximum: MAX_TAGS_LENGTH }, allow_nil: true, if: -> { new_record? || will_save_change_to_tags? }

  class PendingCapExceeded < StandardError; end

  validates :status, inclusion: { in: STATUSES }, allow_nil: true

  # Moderation-state visibility policy:
  # - Admins can access flashcards in any moderation state.
  # - Published flashcards are accessible to all authenticated users.
  # - Unmoderated flashcards (waiting_approval / pending) are only accessible to their author
  #   (and admins), so authors can study their own cards while awaiting moderation without
  #   exposing them to other players.
  # - Rejected (not_approved) and soft-deleted (deleted) flashcards are hidden from non-admins.
  scope :visible_to, ->(user) {
    return none unless user
    return all if user.admin?

    where(status: "published")
      .or(where(user_id: user.id, status: AUTHOR_VISIBLE_STATUSES))
  }

  def self.pending_cap_exceeded?(user, requested_count = 1)
    return false unless user

    pending_count = uncached { where(user: user, status: "waiting_approval").count }
    pending_count + requested_count > MAX_PENDING_PER_USER
  end

  def self.pending_cap_error_message
    "Has alcanzado el límite de #{MAX_PENDING_PER_USER} flashcards pendientes de aprobación"
  end

  def self.create_for_user!(user:, attributes_list:, enforce_pending_cap: true)
    user.with_lock do
      if enforce_pending_cap
        pending_to_create = attributes_list.count { |attrs| (attrs[:status] || attrs["status"]) == "waiting_approval" }
        if pending_to_create.positive? && pending_cap_exceeded?(user, pending_to_create)
          raise PendingCapExceeded, pending_cap_error_message
        end
      end

      attributes_list.map do |attrs|
        flashcard = create!(attrs.merge(user: user))
        user.user_flashcards.create!(flashcard: flashcard)
        flashcard
      end
    end
  end
end
