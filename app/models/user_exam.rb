class UserExam < ApplicationRecord
  belongs_to :user
  belongs_to :exam
  has_many :user_exam_answers, dependent: :destroy
  has_many :exam_questions, through: :exam

  scope :complete, -> { where(status: "completed") }
  scope :in_progress, -> { where(status: "in_progress") }

  def calculate_score
    user_exam_answers.sum(:points_earned)
  end

  def normalized_draft_answers
    return {} unless draft_answers.is_a?(Hash)

    draft_answers.each_with_object({}) do |(eq_id, answer_id), acc|
      next if answer_id.nil?

      acc[eq_id.to_s] = answer_id.to_i
    end
  end

  def normalized_flagged_question_ids
    return [] unless flagged_question_ids.is_a?(Array)

    flagged_question_ids.map(&:to_i).uniq
  end

  def effective_started_at
    started_at || created_at
  end

  def expires_at
    limit = exam&.time_limit.to_i
    return nil unless limit.positive? && effective_started_at.present?

    effective_started_at + limit.minutes
  end

  def remaining_seconds(now = Time.current)
    deadline = expires_at
    return nil unless deadline

    [ (deadline - now).ceil, 0 ].max
  end

  def expired?(now = Time.current)
    deadline = expires_at
    deadline.present? && now >= deadline
  end

  def server_elapsed_seconds(now = Time.current)
    start = effective_started_at
    return elapsed_seconds.to_i unless start

    elapsed = [ (now - start).floor, 0 ].max
    limit = exam&.time_limit.to_i
    limit.positive? ? [ elapsed, limit * 60 ].min : elapsed
  end

  def graded_results
    ordered_questions = exam.exam_questions.includes(question: [ :answers, :category, { clinical_case: :category } ]).order(:position, :id)
    answers_by_eq = user_exam_answers.includes(:answer).index_by(&:exam_question_id)

    ordered_questions.map do |eq|
      uea = answers_by_eq[eq.id]
      correct_answer = eq.question.answers.find(&:is_correct?)
      explanation = correct_answer&.description.presence || uea&.answer&.description.presence || ""
      category = eq.question.effective_category || exam.category

      {
        exam_question_id: eq.id,
        question_id: eq.question_id,
        position: eq.position,
        question_text: eq.question.text,
        category_name: category&.name,
        selected_answer_id: uea&.answer_id,
        selected_answer_text: uea&.answer&.text,
        correct_answer_id: correct_answer&.id,
        correct_answer_text: correct_answer&.text,
        is_correct: uea ? !!uea.is_correct : false,
        unanswered: uea.nil?,
        points_earned: uea&.points_earned || 0,
        points: eq.points || 1,
        explanation: explanation
      }
    end
  end
end
