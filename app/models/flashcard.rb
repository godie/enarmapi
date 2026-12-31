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
  before_validation :strip_rejection_reason
  # Al publicar o restaurar una tarjeta rechazada se limpia el motivo: una vez
  # visible a otros jugadores no debe seguir exponiendo por que se rechazo.
  before_save :clear_rejection_reason_when_leaving_not_approved
  # Rechazar exige motivo de texto no vacio, pero solo al cambiar a not_approved:
  # asi las flashcards ya rechazadas antes de esta columna (motivo NULL) se pueden
  # seguir editando.
  validate :rejection_reason_must_be_valid

  # Serializacion compartida (index/show/due): el motivo de rechazo nunca se
  # expone a traves de ella. Solo se lee por la ruta de admin (flashcard_json)
  # o por el camino del autor (users/me/contributions). Ver enarmapi#379.
  # `as_json` es suficiente para rutas directas, pero Rails serializa las
  # asociaciones anidadas (p. ej. `include: :flashcard` en GET /flashcards/due)
  # a traves de `serializable_hash`, que no invoca `as_json`. Por eso se omite
  # el campo en ambas capas.
  def as_json(options = {})
    super(options).except("rejection_reason")
  end

  def serializable_hash(options = nil)
    super(options).except("rejection_reason")
  end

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

  private

  def strip_rejection_reason
    raw = rejection_reason_before_type_cast
    self.rejection_reason = raw.strip if raw.is_a?(String)
  end

  def rejection_reason_must_be_valid
    raw = rejection_reason_before_type_cast
    if !raw.nil? && !raw.is_a?(String)
      errors.add(:rejection_reason, "debe ser texto")
      return
    end

    return unless status == "not_approved" && will_save_change_to_status?

    if !raw.is_a?(String) || raw.strip.blank?
      errors.add(:rejection_reason, "es obligatorio")
    end
  end

  def clear_rejection_reason_when_leaving_not_approved
    return unless will_save_change_to_status? && status_was == "not_approved" && status != "not_approved"

    self.rejection_reason = nil
  end
end
