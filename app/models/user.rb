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
  def stats
    {
      total_answers: user_answers.count,
      correct_answers: user_answers.correct.count,
      incorrect_answers: user_answers.incorrect.count,
      accuracy_percentage: calculate_accuracy,
      questions_answered: answered_questions.distinct.count,
      clinical_cases_solved: solved_clinical_cases_count,
      last_activity: user_answers.maximum(:created_at),
      progress_by_specialty: progress_by_specialty
    }
  end

  def solved_clinical_cases_count
    answered_questions.where.not(clinical_case_id: nil).distinct.count(:clinical_case_id)
  end

  # Avance por especialidad para el dashboard. Usa la especialidad efectiva de
  # la pregunta (mismo criterio que Question#effective_category) y cuenta
  # PREGUNTAS DISTINTAS: responder la misma pregunta varias veces no infla el
  # avance. accuracy se calcula sobre el ULTIMO intento de cada pregunta.
  def progress_by_specialty
    latest_attempt = user_answers
      .includes(question: { clinical_case: :category })
      .order(:created_at, :id)
      .each_with_object({}) { |ua, acc| acc[ua.question_id] = ua if ua.question }

    latest_attempt.values.group_by { |ua| ua.question.effective_category }.filter_map do |category, answers|
      next if category.nil?

      total_questions = Question.by_category(category.id).count
      answered = answers.size
      correct = answers.count(&:is_correct?)
      {
        category_id: category.id,
        name: category.name,
        answered: answered,
        correct: correct,
        total_questions: total_questions,
        accuracy: (correct.to_f / answered * 100).round(2),
        progress: total_questions.zero? ? 0.0 : [ (answered.to_f / total_questions * 100).round(1), 100.0 ].min
      }
    end.sort_by { |entry| -entry[:answered] }
  end

  def calculate_accuracy
    return 0 if user_answers.count.zero?
    ((user_answers.correct.count.to_f / user_answers.count) * 100).round(2)
  end

  def total_points
    achievement_points = achievements.sum(:points) || 0
    correct_answer_points = user_answers.correct.distinct.count(:question_id)
    achievement_points + correct_answer_points
  end

  def answered?(question)
    user_answers.exists?(question: question)
  end

  def answer_for(question)
    user_answers.find_by(question: question)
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

  def self.parse_category_id(value)
    case value
    when Integer
      value if value.positive?
    when String
      stripped = value.strip
      stripped.to_i if /\A\d+\z/.match?(stripped) && stripped.to_i.positive?
    end
  end

  def self.candidate_specialty_category_ids(preferences)
    priority_id = parse_category_id(preferences["priority_category_id"])
    first_specialty_id = if preferences["specialties"].is_a?(Array)
      parse_category_id(preferences["specialties"].first)
    end
    [ priority_id, first_specialty_id ].compact.uniq
  end

  def self.display_specialties_for(users)
    user_list = users.to_a
    return {} if user_list.empty?

    prefs_by_user_id = {}
    category_ids = []

    user_list.each do |user|
      prefs = user.preferences_hash
      prefs_by_user_id[user.id] = prefs
      category_ids.concat(candidate_specialty_category_ids(prefs))
    end

    category_ids.uniq!
    category_names_by_id = if category_ids.any?
      Category.where(id: category_ids).pluck(:id, :name).to_h
    else
      {}
    end

    user_list.each_with_object({}) do |user, result|
      result[user.id] = resolve_specialty_from_preferences(prefs_by_user_id[user.id], category_names_by_id)
    end
  end

  def self.resolve_specialty_from_preferences(preferences, category_names_by_id)
    candidate_specialty_category_ids(preferences).each do |category_id|
      name = category_names_by_id[category_id]
      return name if name.present?
    end

    legacy = preferences["specialty"]
    legacy.is_a?(String) ? legacy.strip.presence : nil
  end

  def display_specialty(category_names_by_id = nil)
    prefs = preferences_hash
    if category_names_by_id.nil?
      candidate_ids = self.class.candidate_specialty_category_ids(prefs)
      category_names_by_id = candidate_ids.any? ? Category.where(id: candidate_ids).pluck(:id, :name).to_h : {}
    end

    self.class.resolve_specialty_from_preferences(prefs, category_names_by_id)
  end

  def answered_questions
    Question.joins(:user_answers).where(user_answers: { user_id: id })
  end

  # Para práctica - obtener preguntas no respondidas
  def unanswered_questions
    Question.visible_to_players.where.not(id: answered_questions.select(:id))
  end

  def questions_by_category
    answered_questions
      .joins(clinical_case: :category)
      .group("categories.name")
      .count
  end

  private

  def reset_email_verification
    self.email_verified_at = nil
  end

  def advance_token_version_atomically
    self.class.where(id: id).update_all("token_version = token_version + 1")
    reload
  end
end
