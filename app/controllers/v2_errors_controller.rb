class V2ErrorsController < ApplicationController
  before_action :authenticate_user!

  DEFAULT_LIMIT = 10
  MAX_LIMIT = 50

  def summary
    # Un intento por pregunta (el ultimo): fallar la misma pregunta varias veces
    # no debe contarla varias veces. Solo se listan las que siguen mal.
    answers = Current.user.user_answers
      .includes(:answer, question: [ :answers, :category, { clinical_case: :category } ])
      .order(created_at: :asc, id: :asc)
    last_attempt = answers.each_with_object({}) { |ua, acc| acc[ua.question_id] = ua }
    failed_answers = last_attempt.values.select { |ua| ua.is_correct == false }.sort_by { |ua| -ua.id }

    # Agrupar por especialidad (categoría) para el resumen
    specialties_count = failed_answers.each_with_object(Hash.new(0)) do |ua, hash|
      category = ua.question.effective_category
      hash[category] += 1 if category
    end

    most_failed_specialties = specialties_count.map do |category, count|
      { id: "esp#{category.id}", name: category.name, count: count }
    end.sort_by { |s| -s[:count] }.take(5)

    offset = [ params[:offset].to_i, 0 ].max
    raw_limit = params[:limit].to_i
    limit = raw_limit.positive? ? [ raw_limit, MAX_LIMIT ].min : DEFAULT_LIMIT

    total_failed_count = failed_answers.length
    total_specialties_count = specialties_count.length
    paginated_failed = failed_answers.slice(offset, limit) || []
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
