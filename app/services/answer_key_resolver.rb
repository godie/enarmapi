# frozen_string_literal: true

# Decide si una pregunta importada de un PDF tiene una clave de respuestas
# confiable. Nunca adivina: sin clave explicita y valida pide revision humana.
# Ver enarmapi#164.
class AnswerKeyResolver
  def self.resolve(question)
    return needs_review unless question.is_a?(Hash) && question["key_status"] == "found"

    answers = question["answers"]
    return needs_review unless answers.is_a?(Array)

    indices = answers.each_index.select { |index| marked_correct?(answers[index]) }
    return needs_review if indices.empty?

    { status: :found, correct_indices: indices }
  end

  def self.marked_correct?(answer)
    answer.is_a?(Hash) && answer["is_correct"] == true
  end
  private_class_method :marked_correct?

  def self.needs_review
    { status: :needs_review, correct_indices: [] }
  end
  private_class_method :needs_review
end
