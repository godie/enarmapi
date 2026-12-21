class Exam < ApplicationRecord
  belongs_to :category

  has_many :exam_questions, -> { order(:position) }, dependent: :destroy, inverse_of: :exam
  has_many :questions, through: :exam_questions
  has_many :user_exams, dependent: :destroy
  has_many :users, through: :user_exams

  accepts_nested_attributes_for :exam_questions, allow_destroy: true

  validates :name, presence: true
  # Invariante de publicacion sobre el estado FINAL: un examen activo no puede
  # contener preguntas cuya clave de respuestas no haya sido confirmada.
  # Aplica en create/update y con exam_questions anidadas (incluso si no se
  # envia `active`). Ver enarmapi#164.
  validate :active_requires_confirmed_keys

  def total_points
    exam_questions.sum(:points)
  end

  private

  def active_requires_confirmed_keys
    return unless ActiveModel::Type::Boolean.new.cast(active)

    # No CARGAR la asociacion (invalidaria los nested attributes): se juntan
    # los ids en memoria (cambios pendientes) y los ya persistidos, excluyendo
    # los marcados para destruir.
    target = exam_questions.target
    ids = target.reject(&:marked_for_destruction?).map(&:question_id).compact
    if persisted?
      destroyed = target.select(&:marked_for_destruction?).map(&:id).compact
      relation = exam_questions.where.not(question_id: nil)
      relation = relation.where.not(id: destroyed) if destroyed.any?
      ids += relation.pluck(:question_id)
    end
    ids = ids.uniq
    return if ids.empty?

    if Question.where(id: ids, needs_review: true).exists?
      errors.add(:active, "no se puede activar con preguntas pendientes de revisión de clave")
    end
  end
end
