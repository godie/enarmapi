class V2ErrorsController < ApplicationController
  before_action :authenticate_user!

  def summary
    # Un intento por pregunta (el ultimo): fallar la misma pregunta varias veces
    # no debe contarla varias veces. Solo se listan las que siguen mal.
    answers = Current.user.user_answers
      .includes(question: [ :answers, { clinical_case: :category } ])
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

    recent_failed_questions = failed_answers.take(10).map do |ua|
      correct_answer = ua.question.answers.find(&:is_correct?)
      explanation = correct_answer&.description.presence || ua.answer&.description.presence
      {
        id: "q#{ua.question.id}",
        question: ua.question.text,
        correctAnswer: correct_answer&.text,
        userAnswer: ua.answer.text,
        explanation: explanation
      }
    end

    render json: {
      mostFailedSpecialties: most_failed_specialties,
      recentFailedQuestions: recent_failed_questions
    }
  end
end
