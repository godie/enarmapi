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

  test "returns exact totalFailedCount and totalSpecialtiesCount when more than five specialties have errors" do
    categories = 7.times.map { |i| Category.create!(name: "Especialidad #{i}-#{SecureRandom.hex(2)}") }

    # Create 2 failed questions in each of the 7 specialties => 14 unique failed questions across 7 specialties
    categories.each_with_index do |cat, idx|
      2.times do |j|
        q = Question.create!(text: "Pregunta #{idx}-#{j}", category: cat)
        wrong = q.answers.create!(text: "Incorrecta", is_correct: false)
        q.answers.create!(text: "Correcta", is_correct: true)
        UserAnswer.create!(user: @user, question: q, answer: wrong)
      end
    end

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 5, json["mostFailedSpecialties"].length
    assert_equal 7, json["totalSpecialtiesCount"]
    assert_equal 14, json["totalFailedCount"]
    assert_equal 10, json["recentFailedQuestions"].length
    assert_equal true, json["hasMoreQuestions"]
  end

  test "includes specialty, category_id, and clinical_case_id on recentFailedQuestions for both case and standalone questions" do
    case_category = Category.create!(name: "Cardiología #{SecureRandom.hex(2)}")
    clinical_case = ClinicalCase.create!(name: "Caso clínico IAM", description: "Paciente con dolor torácico", category: case_category)
    case_question = Question.create!(text: "¿Diagnóstico más probable?", clinical_case: clinical_case)
    case_wrong = case_question.answers.create!(text: "Angina", is_correct: false)
    case_question.answers.create!(text: "IAM", is_correct: true)

    UserAnswer.create!(user: @user, question: @question, answer: @wrong)
    UserAnswer.create!(user: @user, question: case_question, answer: case_wrong)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    standalone_entry = json["recentFailedQuestions"].find { |item| item["id"] == "q#{@question.id}" }
    case_entry = json["recentFailedQuestions"].find { |item| item["id"] == "q#{case_question.id}" }

    assert_equal @category.name, standalone_entry["specialty"]
    assert_equal @category.id, standalone_entry["category_id"]
    assert_nil standalone_entry["clinical_case_id"]

    assert_equal case_category.name, case_entry["specialty"]
    assert_equal case_category.id, case_entry["category_id"]
    assert_equal clinical_case.id, case_entry["clinical_case_id"]
  end

  test "supports offset and limit pagination with cap at 50 and safe defaults" do
    12.times do |i|
      q = Question.create!(text: "Pregunta paginada #{i}", category: @category)
      wrong = q.answers.create!(text: "Mal #{i}", is_correct: false)
      q.answers.create!(text: "Bien #{i}", is_correct: true)
      UserAnswer.create!(user: @user, question: q, answer: wrong)
    end

    # First page (default limit 10, offset 0)
    get "/v2/errors/summary", headers: @headers
    assert_response :success
    page1 = JSON.parse(response.body)
    assert_equal 12, page1["totalFailedCount"]
    assert_equal 10, page1["recentFailedQuestions"].length
    assert_equal true, page1["hasMoreQuestions"]

    # Second page (offset 10, limit 10)
    get "/v2/errors/summary", params: { offset: 10, limit: 10 }, headers: @headers
    assert_response :success
    page2 = JSON.parse(response.body)
    assert_equal 12, page2["totalFailedCount"]
    assert_equal 2, page2["recentFailedQuestions"].length
    assert_equal false, page2["hasMoreQuestions"]

    page1_ids = page1["recentFailedQuestions"].map { |q| q["id"] }
    page2_ids = page2["recentFailedQuestions"].map { |q| q["id"] }
    assert_empty(page1_ids & page2_ids)

    # Custom limit and negative offset fallback
    get "/v2/errors/summary", params: { offset: -5, limit: 4 }, headers: @headers
    assert_response :success
    custom = JSON.parse(response.body)
    assert_equal 4, custom["recentFailedQuestions"].length
    assert_equal true, custom["hasMoreQuestions"]

    # Limit above 50 is capped at 50 (returns all 12 here, no error)
    get "/v2/errors/summary", params: { offset: 0, limit: 100 }, headers: @headers
    assert_response :success
    capped = JSON.parse(response.body)
    assert_equal 12, capped["recentFailedQuestions"].length
    assert_equal false, capped["hasMoreQuestions"]
  end

  test "caps limit at 50 when more than 50 failed questions exist" do
    52.times do |i|
      q = Question.create!(text: "Pregunta masiva #{i}", category: @category)
      wrong = q.answers.create!(text: "Mal", is_correct: false)
      q.answers.create!(text: "Bien", is_correct: true)
      UserAnswer.create!(user: @user, question: q, answer: wrong)
    end

    get "/v2/errors/summary", params: { offset: 0, limit: 100 }, headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 52, json["totalFailedCount"]
    assert_equal 50, json["recentFailedQuestions"].length
    assert_equal true, json["hasMoreQuestions"]
  end
end
