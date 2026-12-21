require "test_helper"

# Preguntas y claves SINTETICAS (numeros y letras): nada de contenido real de
# examenes. Ver enarmapi#164.
class AnswerKeyResolverTest < ActiveSupport::TestCase
  def question(key_status, answers, key_ref: "1")
    { "key_ref" => key_ref, "key_status" => key_status, "answers" => answers }
  end

  def answers(*flags)
    flags.each_with_index.map { |flag, i| { "text" => "Opcion #{i}", "is_correct" => flag } }
  end

  test "a verified key with one letter marks that option" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, true, false)), "1. B")
    assert_equal :found, result[:status]
    assert_equal [ 1 ], result[:correct_indices]
  end

  test "a verified key with several letters marks every option" do
    result = AnswerKeyResolver.resolve(
      question("found", answers(true, false, true), key_ref: "2"), "1. B\n2. A, C"
    )
    assert_equal :found, result[:status]
    assert_equal [ 0, 2 ], result[:correct_indices]
  end

  test "missing, ambiguous, nil and unknown key_status never guess" do
    [ "missing", "ambiguous", nil, "unknown" ].each do |status|
      result = AnswerKeyResolver.resolve(question(status, answers(false, true, false)), "1. B")
      assert_equal :needs_review, result[:status], "status=#{status.inspect}"
      assert_empty result[:correct_indices]
    end
  end

  test "an invented answer without a matching key is rejected" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, true, false)), "")
    assert_equal :needs_review, result[:status]
    assert_empty result[:correct_indices]
  end

  test "an invented answer whose flags disagree with the key is rejected" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, true, false)), "1. A")
    assert_equal :needs_review, result[:status]
  end

  test "a key for a different question position is rejected" do
    result = AnswerKeyResolver.resolve(
      question("found", answers(false, true, false), key_ref: "9"), "1. B\n2. A"
    )
    assert_equal :needs_review, result[:status]
  end

  test "a contradictory key for the same position is rejected" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, true, false)), "1. B\n1. C")
    assert_equal :needs_review, result[:status]
  end

  test "an unreadable key line for the position is rejected" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, true, false)), "1. ?")
    assert_equal :needs_review, result[:status]
  end

  test "a key letter beyond the available options is rejected" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, true)), "1. D")
    assert_equal :needs_review, result[:status]
  end

  test "found with zero marked answers is treated as needs_review" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, false)), "1. B")
    assert_equal :needs_review, result[:status]
  end

  test "mixed or invalid values in the payload are rejected" do
    [ [ { "text" => "A", "is_correct" => "true" } ],
      [ { "text" => "A", "is_correct" => true }, { "text" => "", "is_correct" => false } ],
      [ { "text" => "A", "is_correct" => true }, { "is_correct" => false } ],
      [ { "text" => "A", "is_correct" => true }, nil ] ].each do |bad_answers|
      assert_equal :needs_review,
                   AnswerKeyResolver.resolve(question("found", bad_answers), "1. A")[:status]
    end
  end

  test "malformed input does not raise and does not guess" do
    [ nil, {}, { "key_status" => "found" },
      { "key_status" => "found", "answers" => "no" },
      { "key_status" => "found", "answers" => [ nil, 7, "x" ] } ].each do |input|
      assert_equal :needs_review, AnswerKeyResolver.resolve(input, "1. B")[:status]
    end
  end

  test "does not mutate the input" do
    input = question("found", answers(false, true))
    before = Marshal.load(Marshal.dump(input))
    AnswerKeyResolver.resolve(input, "1. B")
    assert_equal before, input
  end
end
