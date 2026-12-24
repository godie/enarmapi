# frozen_string_literal: true

# Moderacion atomica de una contribucion de pregunta pendiente. Conserva el
# bloqueo de fila y la confirmacion de clave antes de publicar.
class QuestionContributionModerator
  Result = Data.define(:outcome, :question)

  def self.call(question_id:, status:, correct_answer_id: nil, rejection_reason: nil)
    new(question_id: question_id, status: status,
        correct_answer_id: correct_answer_id, rejection_reason: rejection_reason).call
  end

  def initialize(question_id:, status:, correct_answer_id: nil, rejection_reason: nil)
    @question_id = question_id
    @status = status
    @correct_answer_id = correct_answer_id.to_s
    @rejection_reason = rejection_reason
  end

  def call
    result = nil

    Question.transaction do
      question = Question.lock.find_by(id: @question_id, status: :pending)
      if question.nil?
        result = Result.new(outcome: :not_found, question: nil)
        next
      end

      if @status == "published"
        unless @correct_answer_id.match?(/\A[1-9]\d*\z/) && question.answers.exists?(id: @correct_answer_id.to_i)
          result = Result.new(outcome: :invalid_key, question: question)
          raise ActiveRecord::Rollback
        end
      end

      attrs = { status: @status }
      attrs[:rejection_reason] = @rejection_reason.to_s.strip if @status == "rejected"
      if @status == "published"
        question.confirming_key = true
        question.answers.where.not(id: @correct_answer_id.to_i).update_all(is_correct: false)
        question.answers.find(@correct_answer_id.to_i).update!(is_correct: true)
        attrs[:needs_review] = false
      end

      if question.update(attrs)
        result = Result.new(outcome: :ok, question: question)
      else
        result = Result.new(outcome: :invalid, question: question)
      end
    end

    result
  end
end
