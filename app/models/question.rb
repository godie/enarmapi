class Question < ApplicationRecord
  enum :status, { pending: 0, published: 1, rejected: 2 }, default: :published

  belongs_to :clinical_case, optional: true, inverse_of: :questions
  belongs_to :category, optional: true
  belongs_to :user, optional: true

  has_many :answers, dependent: :destroy
  has_many :user_answers, dependent: :destroy
  has_many :practicing_users, through: :user_answers, source: :user
  has_many :exam_questions, dependent: :destroy
  has_many :exams, through: :exam_questions

  accepts_nested_attributes_for :answers, allow_destroy: true

  validates :text, presence: true
  validates :rejection_reason, presence: true, if: -> { rejected? && will_save_change_to_status? }
  validate :clinical_case_or_category_present

  # Solo confirm_answer_keys activa este flag en memoria para poder escribir
  # is_correct durante la confirmacion. Ver enarmapi#232.
  attr_accessor :confirming_key

  # Si una edicion posterior deja 0 o >1 respuestas correctas, la publicacion
  # queda invalidada: los examenes activos que la contienen se desactivan.
  # Ver enarmapi#164 y #232.
  after_save :invalidate_published_exams_without_key

  # Lista blanca de atributos publicos: ninguna columna nueva se expone por
  # defecto en el JSON de jugadores/catalogos (ver enarmapi#234). Los campos
  # internos de sugerencias solo se incluyen explicitamente en la ruta admin
  # de revision de claves.
  PUBLIC_ATTRIBUTES = %w[
    id text category_id clinical_case_id created_at updated_at needs_review
  ].freeze

  # Se filtra con :only (intersecado con la lista blanca) y se delega a Rails
  # la resolucion de :include/:methods: asi no se pierden asociaciones pasadas
  # como Hash (p. ej. include: { answers: { only: [...] } }). Ver #234.
  def serializable_hash(options = nil)
    options = (options || {}).symbolize_keys
    requested = options[:only] ? Array(options[:only]).map(&:to_s) : PUBLIC_ATTRIBUTES
    super(options.merge(only: requested & PUBLIC_ATTRIBUTES))
  end

  def confirming_key?
    !!@confirming_key
  end

  # Conteo del estado FINAL de las respuestas, incluidos cambios en memoria de
  # un nested edit (evita desactivar el examen por un estado intermedio).
  def correct_answer_count
    # El target tiene los cambios en memoria del nested edit aunque la
    # asociacion no este marcada como loaded?; las filas fuera del target se
    # cuentan desde la base de datos.
    target = answers.target.reject(&:marked_for_destruction?)
    ids = target.map(&:id).compact
    outside = answers.where(is_correct: true)
    outside = outside.where.not(id: ids) if ids.any?
    outside.count + target.count(&:is_correct?)
  end

  def invalidate_exams_if_key_invalid
    return if key_confirmation_required? && needs_review? # sin confirmar: examen ya inactivo
    return if correct_answer_count == 1

    exams.where(active: true).update_all(active: false)
    # Si se elimino/rompio la clave ya confirmada, exigir nueva confirmacion.
    if key_confirmation_required? && !needs_review?
      update_column(:needs_review, true)
    end
  end

  scope :visible_to_players, -> { published }
  scope :not_visible_to_players, -> { where(needs_review: true).or(where.not(status: :published)) }

  scope :by_category, ->(category_id) {
    visible_to_players
      .left_joins(:clinical_case)
      .where(
        "(questions.category_id = :category_id) OR (clinical_cases.category_id = :category_id)",
        category_id: category_id
      )
  }

  def self.visible_counts_by_category(category_ids)
    ids = Array(category_ids).compact.uniq
    return {} if ids.empty?

    effective_category_sql = "COALESCE(questions.category_id, clinical_cases.category_id)"

    visible_to_players
      .left_joins(:clinical_case)
      .where("#{effective_category_sql} IN (?)", ids)
      .group(Arel.sql(effective_category_sql))
      .count
      .each_with_object({}) { |(cat_id, count), acc| acc[cat_id.to_i] = count.to_i }
  end

  def effective_category
    category || clinical_case&.category
  end

  def effective_category_id
    category_id || clinical_case&.category_id
  end

  def published_for_practice?
    published? && (clinical_case.nil? || clinical_case.published?)
  end

  private

  def invalidate_published_exams_without_key
    invalidate_exams_if_key_invalid
  end

  def clinical_case_or_category_present
    is_associated_with_clinical_case = clinical_case.present? || clinical_case_id.present?
    is_associated_with_category = category.present? || category_id.present?

    if !is_associated_with_clinical_case && !is_associated_with_category
      errors.add(:base, "La pregunta debe estar asociada a un caso clínico o a una categoría")
    end

    if is_associated_with_clinical_case && category_id.present?
      errors.add(:base, "La pregunta no puede estar asociada a un caso clínico y a una categoría directamente")
    end
  end
end
