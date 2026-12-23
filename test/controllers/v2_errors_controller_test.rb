require "test_helper"

class V2ErrorsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email: "errors-#{SecureRandom.hex(4)}@example.com", password: "password123", username: "err#{SecureRandom.hex(3)}")
    @headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: @user.id)}" }

    @category = Category.create!(name: "Errors Cat #{SecureRandom.hex(3)}")
    @question = Question.create!(text: "q repetida", category: @category)
    @wrong = @question.answers.create!(text: "mal", is_correct: false)
    @right = @question.answers.create!(text: "bien", is_correct: true)
  end

  test "recent failed questions are unique by question" do
    3.times { UserAnswer.create!(user: @user, question: @question, answer: @wrong) }

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    qid = "q#{@question.id}"
    assert_equal 1, json["recentFailedQuestions"].count { |item| item["id"] == qid },
                 "the same failed question must appear once"
  end

  test "specialties count unique failed questions, not attempts" do
    3.times { UserAnswer.create!(user: @user, question: @question, answer: @wrong) }

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    entry = json["mostFailedSpecialties"].find { |s| s["name"] == @category.name }
    assert_not_nil entry
    assert_equal 1, entry["count"], "count must be distinct questions failed"
  end

  test "recent failed questions use the last attempt" do
    UserAnswer.create!(user: @user, question: @question, answer: @wrong)
    UserAnswer.create!(user: @user, question: @question, answer: @right)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    qid = "q#{@question.id}"
    assert_nil json["recentFailedQuestions"].find { |item| item["id"] == qid },
               "a question answered correctly on the last attempt must not be listed as failed"
  end

  test "correctAnswer comes from the correct answer when it exists" do
    UserAnswer.create!(user: @user, question: @question, answer: @wrong)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    entry = json["recentFailedQuestions"].find { |item| item["id"] == "q#{@question.id}" }
    assert_equal @right.text, entry["correctAnswer"]
  end

  test "explanation uses correct answer description when wrong answer description is blank" do
    @wrong.update!(description: "")
    @right.update!(description: "El sulfato de magnesio es de primera línea en preeclampsia severa.")
    UserAnswer.create!(user: @user, question: @question, answer: @wrong)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    entry = json["recentFailedQuestions"].find { |item| item["id"] == "q#{@question.id}" }
    assert_equal "El sulfato de magnesio es de primera línea en preeclampsia severa.", entry["explanation"]
  end

  test "explanation prefers correct answer description over wrong answer description" do
    @wrong.update!(description: "Nota del distractor")
    @right.update!(description: "Perla clínica de la respuesta correcta")
    UserAnswer.create!(user: @user, question: @question, answer: @wrong)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    entry = json["recentFailedQuestions"].find { |item| item["id"] == "q#{@question.id}" }
    assert_equal "Perla clínica de la respuesta correcta", entry["explanation"]
  end

  test "explanation falls back to wrong answer description when correct answer description is blank" do
    @wrong.update!(description: "La hidralazina controla la TA pero no previene convulsiones.")
    @right.update!(description: "   ")
    UserAnswer.create!(user: @user, question: @question, answer: @wrong)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    entry = json["recentFailedQuestions"].find { |item| item["id"] == "q#{@question.id}" }
    assert_equal "La hidralazina controla la TA pero no previene convulsiones.", entry["explanation"]
  end

  test "explanation is nil when neither correct nor wrong answer has a non-blank description" do
    @wrong.update!(description: "  ")
    @right.update!(description: "")
    UserAnswer.create!(user: @user, question: @question, answer: @wrong)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    entry = json["recentFailedQuestions"].find { |item| item["id"] == "q#{@question.id}" }
    assert_nil entry["explanation"]
  end
end
