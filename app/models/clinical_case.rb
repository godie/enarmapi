class ClinicalCase < ApplicationRecord
  MAX_IMAGE_SIZE = 5.megabytes
  ALLOWED_IMAGE_TYPES = [ "image/png", "image/jpeg" ].freeze
  MAX_PENDING_PER_USER = 20

  class PendingCapExceeded < StandardError; end

  belongs_to :category
  # Autor del caso (opcional: casos antiguos o creados por admin sin autor).
  belongs_to :user, optional: true
  has_one_attached :image
  has_many :questions, dependent: :destroy, inverse_of: :clinical_case
  accepts_nested_attributes_for :questions, allow_destroy: true
  self.per_page = 10

  enum :status, { pending: 0, published: 1, rejected: 2 }

  validates :name, presence: true
  # Rechazar exige motivo, pero solo al cambiar a rejected: asi los casos ya
  # rechazados antes de esta columna (motivo NULL) se pueden seguir editando.
  validates :rejection_reason, presence: true, if: -> { rejected? && will_save_change_to_status? }
  validate :image_must_be_valid

  def self.pending_cap_exceeded?(user, requested_count = 1)
    return false unless user

    pending_count = uncached { where(user_id: user.id, status: :pending).count }
    pending_count + requested_count > MAX_PENDING_PER_USER
  end

  def self.pending_cap_error_message
    "Has alcanzado el límite de #{MAX_PENDING_PER_USER} casos clínicos pendientes de aprobación"
  end

  def self.create_for_user!(user:, attributes:, enforce_pending_cap: true)
    create_record = lambda do
      clinical_case = new(attributes)
      clinical_case.user_id = user.id if user.present?
      clinical_case.status = :pending if enforce_pending_cap
      clinical_case.save!
      clinical_case
    end

    return create_record.call unless enforce_pending_cap && user.present?

    user.with_lock do
      if pending_cap_exceeded?(user)
        raise PendingCapExceeded, pending_cap_error_message
      end

      create_record.call
    end
  end

  def tag_list
    tags&.split(",")&.map(&:strip) || []
  end

  # Condicion comun de publicacion: al menos una pregunta, ninguna pendiente
  # de revision y exactamente una respuesta correcta por pregunta.
  def publishable?
    question_ids = questions.pluck(:id)
    return false if question_ids.empty?
    return false if Question.where(id: question_ids, needs_review: true).exists?

    counts = Answer.where(question_id: question_ids, is_correct: true).group(:question_id).count
    question_ids.all? { |id| counts[id] == 1 }
  end

  private

  def image_must_be_valid
    return unless image.attached?

    unless ALLOWED_IMAGE_TYPES.include?(image.content_type)
      errors.add(:image, "debe ser PNG o JPG")
    end

    if image.blob.byte_size > MAX_IMAGE_SIZE
      errors.add(:image, "no debe superar 5 MB")
    end
  end
end
