require "test_helper"

# Preguntas sintéticas: nada de contenido real de exámenes.
# Ver enarmapi#164.
class AnswerKeyResolverTest < ActiveSupport::TestCase
  def question(key_status, answers)
    { "key_status" => key_status, "answers" => answers }
  end

  def answers(*flags)
    flags.each_with_index.map { |flag, i| { "text" => "Opcion #{i}", "is_correct" => flag } }
  end

  test "found with one correct answer returns that index" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, true, false)))
    assert_equal :found, result[:status]
    assert_equal [ 1 ], result[:correct_indices]
  end

  test "found with several correct answers returns every index" do
    result = AnswerKeyResolver.resolve(question("found", answers(true, false, true)))
    assert_equal :found, result[:status]
    assert_equal [ 0, 2 ], result[:correct_indices]
  end

  test "missing, ambiguous, nil and unknown key_status never guess" do
    [ "missing", "ambiguous", nil, "unknown" ].each do |status|
      result = AnswerKeyResolver.resolve(question(status, answers(false, true, false)))
      assert_equal :needs_review, result[:status], "status=#{status.inspect}"
      assert_empty result[:correct_indices]
    end
  end

  test "found with zero marked answers is treated as needs_review" do
    result = AnswerKeyResolver.resolve(question("found", answers(false, false)))
    assert_equal :needs_review, result[:status]
    assert_empty result[:correct_indices]
  end

  test "only literal true counts as a mark" do
    answers = [ { "text" => "A", "is_correct" => "true" }, { "text" => "B", "is_correct" => 1 } ]
    result = AnswerKeyResolver.resolve(question("found", answers))
    assert_equal :needs_review, result[:status]
  end

  test "malformed input does not raise and does not guess" do
    [ nil, {}, { "key_status" => "found" },
      { "key_status" => "found", "answers" => "no" },
      { "key_status" => "found", "answers" => [ nil, 7, "x" ] } ].each do |input|
      assert_equal :needs_review, AnswerKeyResolver.resolve(input)[:status]
    end
  end

  test "does not mutate the input" do
    input = question("found", answers(false, true))
    before = Marshal.load(Marshal.dump(input))
    AnswerKeyResolver.resolve(input)
    assert_equal before, input
  end
end
