require "test_helper"

# Contrato unitario de la moderacion atomica de contribuciones de pregunta.
class QuestionContributionModeratorTest < ActiveSupport::TestCase
  fixtures :categories

  setup do
    @question = Question.create!(
      text: "Pregunta pendiente", category: categories(:one), status: :pending,
      needs_review: true, key_confirmation_required: true
    )
    @answers = Array.new(4) { |i| @question.answers.create!(text: "Opcion #{i + 1}") }
  end

  test "approve publica y fija una sola respuesta correcta" do
    chosen = @answers[1]
    result = QuestionContributionModerator.call(
      question_id: @question.id, status: "published", correct_answer_id: chosen.id
    )

    assert_equal :ok, result.outcome
    assert_equal "published", result.question.reload.status
    assert_not result.question.needs_review
    assert chosen.reload.is_correct
    assert_equal 1, @question.answers.where(is_correct: true).count
  end

  test "approve con clave invalida no modifica la pregunta" do
    result = QuestionContributionModerator.call(
      question_id: @question.id, status: "published", correct_answer_id: "no-numerico"
    )

    assert_equal :invalid_key, result.outcome
    @question.reload
    assert_equal "pending", @question.status
    assert @question.needs_review
    assert_empty @question.answers.where(is_correct: true)
  end

  test "approve con id de respuesta ajena no modifica la pregunta" do
    other = Question.create!(text: "Otra", category: categories(:one), status: :pending)
    foreign_answer = other.answers.create!(text: "Ajena")

    result = QuestionContributionModerator.call(
      question_id: @question.id, status: "published", correct_answer_id: foreign_answer.id
    )

    assert_equal :invalid_key, result.outcome
    assert_equal "pending", @question.reload.status
  end

  test "reject guarda el motivo y mantiene la pregunta sin clave" do
    result = QuestionContributionModerator.call(
      question_id: @question.id, status: "rejected", rejection_reason: "  Duplicada  "
    )

    assert_equal :ok, result.outcome
    assert_equal "rejected", result.question.reload.status
    assert_equal "Duplicada", result.question.rejection_reason
    assert_empty @question.answers.where(is_correct: true)
  end

  test "solo modera preguntas pendientes" do
    assert_equal :not_found, QuestionContributionModerator.call(
      question_id: -1, status: "rejected", rejection_reason: "N/A"
    ).outcome

    @question.update!(status: :published)
    assert_equal :not_found, QuestionContributionModerator.call(
      question_id: @question.id, status: "rejected", rejection_reason: "N/A"
    ).outcome
  end
end
