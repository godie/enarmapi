class Flashcard < ApplicationRecord
  belongs_to :category, optional: true
  belongs_to :user, optional: true # Creator

  has_many :user_flashcards, dependent: :destroy
  has_many :users, through: :user_flashcards

  validates :front, :back, presence: true

  # status: pending, published, deleted, waiting_approval, not_approved
  STATUSES = %w[pending published deleted waiting_approval not_approved].freeze
  AUTHOR_VISIBLE_STATUSES = %w[published waiting_approval pending].freeze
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

  def visible_to?(user)
    return false unless user
    return true if user.admin?
    return true if status == "published"

    user_id == user.id && AUTHOR_VISIBLE_STATUSES.include?(status)
  end

  def tag_list
    tags&.split(",")&.map(&:strip) || []
  end
end
