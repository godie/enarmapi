class User < ApplicationRecord
  VALID_EMAIL_REGEX = /\A[\w+\-.]+@[a-z\d\-]+(\.[a-z\d\-]+)*\.[a-z]+\z/i
  SENSITIVE_JSON_ATTRIBUTES = %i[password_digest google_id facebook_id].freeze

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
  validates :password, length: { minimum: 6 }, confirmation: true, if: -> { password.present? }

  # Métodos de estadísticas
  def stats
    {
      total_answers: user_answers.count,
      correct_answers: user_answers.correct.count,
      incorrect_answers: user_answers.incorrect.count,
      accuracy_percentage: calculate_accuracy,
      questions_answered: answered_questions.distinct.count,
      last_activity: user_answers.maximum(:created_at),
      progress_by_specialty: progress_by_specialty
    }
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
    correct_answer_points = user_answers.correct.count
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

  def answered_questions
    Question.joins(:user_answers).where(user_answers: { user_id: id })
  end

  # Para práctica - obtener preguntas no respondidas
  def unanswered_questions
    Question.where.not(id: answered_questions.select(:id))
  end

  def questions_by_category
    answered_questions
      .joins(clinical_case: :category)
      .group("categories.name")
      .count
  end

  def as_json(options = nil)
    options = (options || {}).dup
    excluded = Array(options[:except]) + Array(options.delete("except"))
    options[:except] = excluded.map(&:to_sym) | SENSITIVE_JSON_ATTRIBUTES
    super(options)
  end
end
