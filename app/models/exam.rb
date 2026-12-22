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
  validate :active_exam_requires_questions

  def total_points
    exam_questions.sum(:points)
  end

  # Las preguntas del flujo de confirmacion (importadas) solo son utilizables
  # si no estan pendientes Y tienen EXACTAMENTE una respuesta correcta.
  # Lo usan la validacion de publicacion y el inicio/calificacion. Ver #232.
  def key_confirmation_ok?(question_ids = nil)
    relation = questions.where(key_confirmation_required: true)
    relation = relation.where(id: question_ids) if question_ids
    ids = relation.pluck(:id)
    return true if ids.empty?
    return false if Question.where(id: ids).not_visible_to_players.exists?

    counts = Answer.where(question_id: ids, is_correct: true).group(:question_id).count
    ids.all? { |id| counts[id] == 1 }
  end

  private

  # No CARGAR la asociacion (invalidaria los nested attributes): se juntan
  # los ids en memoria (cambios pendientes) y los ya persistidos, excluyendo
  # los marcados para destruir. Estado FINAL de la asociacion.
  def final_question_ids
    target = exam_questions.target
    ids = target.reject(&:marked_for_destruction?).map(&:question_id).compact
    if persisted?
      destroyed = target.select(&:marked_for_destruction?).map(&:id).compact
      relation = exam_questions.where.not(question_id: nil)
      relation = relation.where.not(id: destroyed) if destroyed.any?
      ids += relation.pluck(:question_id)
    end
    ids.uniq
  end

  def active_requires_confirmed_keys
    return unless ActiveModel::Type::Boolean.new.cast(active)

    ids = final_question_ids
    return if ids.empty?

    if Question.where(id: ids).not_visible_to_players.exists? || !key_confirmation_ok?(ids)
      errors.add(:active, "no se puede activar con preguntas sin clave confirmada")
    end
  end

  # Un examen activo debe conservar al menos una pregunta. Se valida el estado
  # FINAL cuando cambia `active` o cuando se tocan las exam_questions (incluidas
  # nested attributes/_destroy). Examenes activos vacios heredados siguen
  # siendo editables si no se tocan las preguntas. Ver #236 y su follow-up.
  def active_exam_requires_questions
    return unless persisted?
    return unless ActiveModel::Type::Boolean.new.cast(active)
    return unless will_save_change_to_active? || exam_questions_touched?

    if final_question_ids.empty?
      errors.add(:active, "no se puede activar un examen sin preguntas")
    end
  end

  def exam_questions_touched?
    # El target trae los cambios pendientes aunque loaded? sea false.
    association(:exam_questions).target.any? do |eq|
      eq.new_record? || eq.marked_for_destruction? || eq.changed?
    end
  end
end
