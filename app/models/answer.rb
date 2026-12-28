class Answer < ApplicationRecord
  belongs_to :question
  has_many :user_answers, dependent: :destroy

  # Lista blanca de atributos publicos: ninguna columna nueva se expone por
  # defecto en el JSON de jugadores/catalogos (ver enarmapi#234).
  PUBLIC_ATTRIBUTES = %w[
    id question_id text description is_correct created_at updated_at
  ].freeze

  # Atributos seguros para jugadores antes de responder: omite la clave
  # (is_correct) y la explicacion (description).
  PLAYER_PUBLIC_ATTRIBUTES = %w[id question_id text].freeze

  def self.serialization_options(reveal_solution:)
    reveal_solution ? {} : { only: PLAYER_PUBLIC_ATTRIBUTES }
  end

  validates :text, length: { maximum: 255 }

  # Writer unico de la clave: solo confirm_answer_keys puede fijar is_correct
  # en una pregunta importada pendiente (lo senala con confirming_key?).
  validate :confirmed_key_invariant
  after_save :invalidate_exams_if_key_invalid
  after_destroy :invalidate_exams_if_key_invalid

  # Mismo patron que Question: :only intersecado y :include/:methods nativos.
  def serializable_hash(options = nil)
    options = (options || {}).symbolize_keys
    requested = options[:only] ? Array(options[:only]).map(&:to_s) : PUBLIC_ATTRIBUTES
    super(options.merge(only: requested & PUBLIC_ATTRIBUTES))
  end

  private

  def confirmed_key_invariant
    q = question
    return unless q&.key_confirmation_required? # CRUD manual de preguntas intacto
    return if q.confirming_key?

    if is_correct? && q.needs_review?
      errors.add(:is_correct, "no se puede fijar en una pregunta pendiente de revisión")
      return
    end
    return if q.needs_review? # sin clave confirmada: solo el confirm puede escribir

    others = q.answers.where(is_correct: true)
    others = others.where.not(id: id) if persisted?
    errors.add(:is_correct, "solo una respuesta puede ser la correcta") if is_correct? && others.exists?
    if is_correct_was && !is_correct? && others.where.not(id: id).count.zero?
      errors.add(:is_correct, "la clave confirmada debe tener una respuesta correcta")
    end
  end

  def invalidate_exams_if_key_invalid
    question&.invalidate_exams_if_key_invalid
  end
end
