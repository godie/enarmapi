class V2ErrorsController < ApplicationController
  before_action :authenticate_user!

  DEFAULT_LIMIT = 10
  MAX_LIMIT = 50

  def summary
    # Un intento por pregunta (el ultimo): fallar la misma pregunta varias veces
    # no debe contarla varias veces. Solo se listan las que siguen mal.
    ranked_attempts = Current.user.user_answers.select(
      :id,
      :question_id,
      :is_correct,
      "ROW_NUMBER() OVER (PARTITION BY user_answers.question_id ORDER BY user_answers.created_at DESC, user_answers.id DESC) AS attempt_rank"
    )

    latest_failed = UserAnswer
      .from(ranked_attempts, :ranked_user_answers)
      .where(ranked_user_answers: { attempt_rank: 1, is_correct: false })

    total_failed_count = latest_failed.count

    offset = [ params[:offset].to_i, 0 ].max
    raw_limit = params[:limit].to_i
    limit = raw_limit.positive? ? [ raw_limit, MAX_LIMIT ].min : DEFAULT_LIMIT

    # Agrupar por especialidad (categoría) para el resumen
    specialty_rows = if total_failed_count.positive?
      latest_failed
        .joins("INNER JOIN questions ON questions.id = ranked_user_answers.question_id")
        .joins("LEFT OUTER JOIN clinical_cases ON clinical_cases.id = questions.clinical_case_id")
        .joins("INNER JOIN categories ON categories.id = COALESCE(questions.category_id, clinical_cases.category_id)")
        .group("categories.id", "categories.name")
        .order(Arel.sql("COUNT(*) DESC, categories.id ASC"))
        .pluck("categories.id", "categories.name", Arel.sql("COUNT(*)"))
    else
      []
    end

    total_specialties_count = specialty_rows.length
    most_failed_specialties = specialty_rows.first(5).map do |category_id, category_name, count|
      { id: "esp#{category_id}", name: category_name, count: count }
    end

    page_ids = if offset < total_failed_count
      latest_failed
        .order(Arel.sql("ranked_user_answers.id DESC"))
        .offset(offset)
        .limit(limit)
        .pluck(Arel.sql("ranked_user_answers.id"))
    else
      []
    end

    paginated_failed = if page_ids.empty?
      []
    else
      Current.user.user_answers
        .where(id: page_ids)
        .includes(:answer, question: [ :answers, :category, { clinical_case: :category } ])
        .order(id: :desc)
    end

    has_more_questions = (offset + paginated_failed.length) < total_failed_count

    recent_failed_questions = paginated_failed.map do |ua|
      correct_answer = ua.question.answers.find(&:is_correct?)
      explanation = correct_answer&.description.presence || ua.answer&.description.presence
      category = ua.question.effective_category
      {
        id: "q#{ua.question.id}",
        question: ua.question.text,
        correctAnswer: correct_answer&.text,
        userAnswer: ua.answer.text,
        explanation: explanation,
        specialty: category&.name,
        category_id: category&.id,
        clinical_case_id: ua.question.clinical_case_id
      }
    end

    render json: {
      mostFailedSpecialties: most_failed_specialties,
      recentFailedQuestions: recent_failed_questions,
      totalFailedCount: total_failed_count,
      totalSpecialtiesCount: total_specialties_count,
      hasMoreQuestions: has_more_questions
    }
  end
end
