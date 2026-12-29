class User < ApplicationRecord
  VALID_EMAIL_REGEX = /\A[\w+\-.]+@[a-z\d\-]+(\.[a-z\d\-]+)*\.[a-z]+\z/i
  # Formato del username: 3-30 caracteres, letras/numeros/_ y . Se exige solo al
  # cambiarlo (no a las cuentas existentes). Ver enarmapi#200.
  USERNAME_REGEX = /\A[a-zA-Z0-9_.]{3,30}\z/
  # Dias entre cambios de username.
  USERNAME_CHANGE_COOLDOWN = 30.days

  has_secure_password validations: false

  enum :role, { player: 0, admin: 1, specialist: 2 }, default: :player

  has_one :specialist_profile, dependent: :destroy
  has_many :sent_messages, class_name: "Message", foreign_key: "sender_id", dependent: :destroy
  has_many :received_messages, class_name: "Message", foreign_key: "receiver_id", dependent: :destroy

  has_many :user_answers, dependent: :destroy
  has_many :practiced_questions, through: :user_answers, source: :question
  has_many :answers, through: :user_answers
  has_many :user_exams, dependent: :destroy
  has_many :taken_exams, through: :user_exams, source: :exam

  has_many :user_achievements, dependent: :destroy
  has_many :achievements, through: :user_achievements
  has_many :clinical_cases, dependent: :nullify, foreign_key: :user_id

  has_many :user_flashcards, dependent: :destroy
  has_many :flashcards, through: :user_flashcards
  has_many :user_coupons, dependent: :destroy
  has_many :coupons, through: :user_coupons
  has_many :subscriptions, dependent: :destroy
  has_many :password_reset_tokens, dependent: :destroy
  has_many :ai_jobs, dependent: :destroy

  # Validaciones
  validates :email, presence: true, uniqueness: { case_sensitive: false }, format: { with: VALID_EMAIL_REGEX }
  validates :username, uniqueness: { case_sensitive: false }, allow_nil: true
  validates :facebook_id, uniqueness: true, allow_nil: true
  validates :google_id, uniqueness: true, allow_nil: true
  # has_secure_password.validations: false: replicamos aqui sus validaciones,
  # con el limite de 72 BYTES que impone bcrypt (no caracteres). Ver #200.
  validates :password, presence: true, on: :create, if: :password_required_on_create?
  validates :password, length: { minimum: 6 }, confirmation: true, if: -> { password.present? }
  validate :password_bytesize_within_bcrypt_limit
  validate :password_without_nul_bytes
  validate :password_not_whitespace_only

  # Se verifica ANTES de super (bcrypt) para no hashear entradas invalidas:
  # NUL bytes o mas de 72 bytes en UTF-8. Ver #200 y #226.
  def password=(unencrypted_password)
    if unencrypted_password.is_a?(String) &&
       (unencrypted_password.include?("\0") || unencrypted_password.bytesize > 72)
      @password = unencrypted_password
      return
    end

    super
  end

  def password_bytesize_within_bcrypt_limit
    errors.add(:password, "no puede superar los 72 bytes") if password.is_a?(String) && password.bytesize > 72
  end

  def password_without_nul_bytes
    errors.add(:password, "contiene caracteres inválidos") if password.is_a?(String) && password.include?("\0")
  end

  def password_not_whitespace_only
    if password.is_a?(String) && !password.empty? && password.blank? && !errors.of_kind?(:password, :blank)
      errors.add(:password, :blank)
    end
  end

  def password_required_on_create?
    facebook_id.blank? && google_id.blank? && (password_digest.blank? || (password.is_a?(String) && password.blank?))
  end

  before_save :reset_email_verification, if: -> { persisted? && will_save_change_to_email? && !will_save_change_to_email_verified_at? }
  # Incremento atomico y monotonico en la base de datos, dentro de la misma
  # transaccion que escribe password_digest: cualquier ruta (cambio de clave,
  # reset o admin PATCH) avanza la version sin depender del valor en memoria.
  after_save :advance_token_version_atomically,
             if: -> { saved_change_to_password_digest? && !previously_new_record? }

  def email_verified?
    email_verified_at.present?
  end

  # --- Cambio de username: una vez cada 30 dias (ver enarmapi#200) ---
  # Fecha en que se puede volver a cambiar (nil = ya se puede / nunca cambio).
  def username_changeable_at
    return nil unless username_changed_at

    username_changed_at + USERNAME_CHANGE_COOLDOWN
  end

  def username_changeable?(now = Time.current)
    next_change = username_changeable_at
    next_change.nil? || next_change <= now
  end

  # Métodos de estadísticas
  def stats(include_progress_by_specialty: true)
    total_answers, correct_answers, incorrect_answers, questions_answered, cases_solved, raw_last_activity =
      user_answers
        .left_joins(:question)
        .pick(
          Arel.sql("COUNT(*)"),
          Arel.sql("COALESCE(SUM(CASE WHEN user_answers.is_correct = TRUE THEN 1 ELSE 0 END), 0)"),
          Arel.sql("COALESCE(SUM(CASE WHEN user_answers.is_correct = FALSE THEN 1 ELSE 0 END), 0)"),
          Arel.sql("COUNT(DISTINCT questions.id)"),
          Arel.sql("COUNT(DISTINCT questions.clinical_case_id)"),
          Arel.sql("MAX(user_answers.created_at)")
        )

    total_answers = total_answers.to_i
    correct_answers = correct_answers.to_i
    incorrect_answers = incorrect_answers.to_i
    accuracy_percentage = total_answers.zero? ? 0 : ((correct_answers.to_f / total_answers) * 100).round(2)
    last_activity = UserAnswer.type_for_attribute(:created_at).cast(raw_last_activity)

    result = {
      total_answers: total_answers,
      correct_answers: correct_answers,
      incorrect_answers: incorrect_answers,
      accuracy_percentage: accuracy_percentage,
      questions_answered: questions_answered.to_i,
      cases_solved: cases_solved.to_i,
      last_activity: last_activity
    }
    if include_progress_by_specialty
      result[:progress_by_specialty] = total_answers.zero? ? [] : progress_by_specialty
    end
    result
  end

  # Avance por especialidad para el dashboard. Usa la especialidad efectiva de
  # la pregunta (mismo criterio que Question#effective_category) y cuenta
  # PREGUNTAS DISTINTAS: responder la misma pregunta varias veces no infla el
  # avance. accuracy se calcula sobre el ULTIMO intento de cada pregunta.
  def progress_by_specialty
    sql = ActiveRecord::Base.sanitize_sql_array([
      <<~SQL.squish,
        SELECT
          categories.id AS category_id,
          categories.name AS name,
          COUNT(*) AS answered,
          COALESCE(SUM(CASE WHEN latest_answers.is_correct = TRUE THEN 1 ELSE 0 END), 0) AS correct
        FROM (
          SELECT
            user_answers.question_id,
            user_answers.is_correct,
            ROW_NUMBER() OVER (
              PARTITION BY user_answers.question_id
              ORDER BY user_answers.created_at DESC, user_answers.id DESC
            ) AS rn
          FROM user_answers
          WHERE user_answers.user_id = ?
        ) AS latest_answers
        INNER JOIN questions ON questions.id = latest_answers.question_id
        LEFT JOIN clinical_cases ON clinical_cases.id = questions.clinical_case_id
        INNER JOIN categories ON categories.id = COALESCE(questions.category_id, clinical_cases.category_id)
        WHERE latest_answers.rn = 1
        GROUP BY categories.id, categories.name
        ORDER BY answered DESC
      SQL
      id
    ])

    rows = self.class.connection.select_all(sql).to_a
    return [] if rows.empty?

    category_ids = rows.map { |row| row["category_id"].to_i }
    totals_by_category = Question.visible_counts_by_category(category_ids)

    rows.map do |row|
      category_id = row["category_id"].to_i
      answered = row["answered"].to_i
      correct = row["correct"].to_i
      total_questions = totals_by_category.fetch(category_id, 0)
      {
        category_id: category_id,
        name: row["name"],
        answered: answered,
        correct: correct,
        total_questions: total_questions,
        accuracy: (correct.to_f / answered * 100).round(2),
        progress: total_questions.zero? ? 0.0 : [ (answered.to_f / total_questions * 100).round(1), 100.0 ].min
      }
    end
  end

  def calculate_accuracy
    total, correct = user_answers.pick(
      Arel.sql("COUNT(*)"),
      Arel.sql("COALESCE(SUM(CASE WHEN user_answers.is_correct = TRUE THEN 1 ELSE 0 END), 0)")
    )
    total = total.to_i
    return 0 if total.zero?

    ((correct.to_i.to_f / total) * 100).round(2)
  end

  def total_points
    achievement_points = achievements.sum(:points) || 0
    correct_answer_points = user_answers.correct.distinct.count(:question_id)
    achievement_points + correct_answer_points
  end

  # preferences puede estar guardado como Hash, o como String JSON en filas
  # viejas (bug de strong params de #161). Devuelve siempre un Hash.
  def preferences_hash
    prefs = preferences
    prefs = JSON.parse(prefs) if prefs.is_a?(String)
    prefs.is_a?(Hash) ? prefs : {}
  rescue JSON::ParserError
    {}
  end

  # Resuelve en lote la especialidad principal de varios usuarios con una sola
  # consulta a Category (evita N+1 en /v2/users/search y /messages).
  def self.specialty_names_for(users)
    user_list = Array(users)
    return {} if user_list.empty?

    category_ids = user_list.flat_map(&:preferred_specialty_category_ids).uniq
    categories_by_id = category_ids.any? ? Category.where(id: category_ids).pluck(:id, :name).to_h : {}

    user_list.each_with_object({}) do |user, resolved|
      resolved[user.id] = user.display_specialty(categories_by_id: categories_by_id)
    end
  end

  def display_specialty(categories_by_id: nil)
    prefs = preferences_hash
    candidate_ids = preferred_specialty_category_ids(prefs)

    if candidate_ids.any?
      lookup = categories_by_id || Category.where(id: candidate_ids).pluck(:id, :name).to_h
      resolved_name = candidate_ids.lazy.filter_map { |cat_id| lookup[cat_id] }.first
      return resolved_name if resolved_name.present?
    end

    legacy = prefs["specialty"]
    legacy.is_a?(String) ? legacy.presence : nil
  end

  def preferred_specialty_category_ids(prefs = preferences_hash)
    priority_id = positive_integer_id(prefs["priority_category_id"])
    first_specialty_id = prefs["specialties"].is_a?(Array) ? positive_integer_id(prefs["specialties"].first) : nil
    [ priority_id, first_specialty_id ].compact.uniq
  end

  def answered_questions
    Question.joins(:user_answers).where(user_answers: { user_id: id })
  end

  private

  def reset_email_verification
    self.email_verified_at = nil
  end

  def advance_token_version_atomically
    self.class.where(id: id).update_all("token_version = token_version + 1")
    reload
  end

  def positive_integer_id(value)
    return value if value.is_a?(Integer) && value.positive?
    return value.to_i if value.is_a?(String) && /\A[1-9]\d*\z/.match?(value.strip)

    nil
  end
end
