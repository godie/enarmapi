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

  test "breaks ties on equal created_at using highest id" do
    same_time = Time.current.change(usec: 0)

    # First question: wrong then right at identical timestamp => latest by id is right (excluded)
    ua_wrong = UserAnswer.create!(user: @user, question: @question, answer: @wrong, created_at: same_time)
    ua_right = UserAnswer.create!(user: @user, question: @question, answer: @right, created_at: same_time)
    assert_operator ua_right.id, :>, ua_wrong.id

    # Second question: two wrong answers at identical timestamp => latest by id wins
    q2 = Question.create!(text: "q empate", category: @category)
    w1 = q2.answers.create!(text: "mal primero", is_correct: false)
    w2 = q2.answers.create!(text: "mal segundo", is_correct: false)
    q2.answers.create!(text: "bien", is_correct: true)
    ua1 = UserAnswer.create!(user: @user, question: q2, answer: w1, created_at: same_time)
    ua2 = UserAnswer.create!(user: @user, question: q2, answer: w2, created_at: same_time)
    assert_operator ua2.id, :>, ua1.id

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 1, json["totalFailedCount"]
    assert_equal 1, json["recentFailedQuestions"].length
    entry = json["recentFailedQuestions"].first
    assert_equal "q#{q2.id}", entry["id"]
    assert_equal "mal segundo", entry["userAnswer"]
  end

  test "excludes attempts where latest is_correct is nil" do
    # Attempt with is_correct: nil only
    ua_nil = UserAnswer.create!(user: @user, question: @question, answer: @wrong)
    ua_nil.update_column(:is_correct, nil)

    # Earlier wrong attempt superseded by a newer is_correct: nil attempt
    q2 = Question.create!(text: "q nil despues de fallo", category: @category)
    w2 = q2.answers.create!(text: "mal", is_correct: false)
    q2.answers.create!(text: "bien", is_correct: true)
    UserAnswer.create!(user: @user, question: q2, answer: w2, created_at: 2.minutes.ago)
    ua_latest_nil = UserAnswer.create!(user: @user, question: q2, answer: w2, created_at: 1.minute.ago)
    ua_latest_nil.update_column(:is_correct, nil)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 0, json["totalFailedCount"]
    assert_equal 0, json["totalSpecialtiesCount"]
    assert_empty json["mostFailedSpecialties"]
    assert_empty json["recentFailedQuestions"]
    assert_equal false, json["hasMoreQuestions"]
  end

  test "out-of-range offset returns empty questions without hydrating UserAnswer records" do
    3.times do |i|
      q = Question.create!(text: "q rango #{i}", category: @category)
      w = q.answers.create!(text: "mal", is_correct: false)
      q.answers.create!(text: "bien", is_correct: true)
      UserAnswer.create!(user: @user, question: q, answer: w)
    end

    hydrated = Hash.new(0)
    subscriber = ActiveSupport::Notifications.subscribe("instantiation.active_record") do |*, payload|
      hydrated[payload[:class_name]] += payload[:record_count]
    end

    begin
      get "/v2/errors/summary", params: { offset: 10, limit: 10 }, headers: @headers
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_response :success
    json = JSON.parse(response.body)
    assert_equal 3, json["totalFailedCount"]
    assert_equal 1, json["totalSpecialtiesCount"]
    assert_equal 1, json["mostFailedSpecialties"].length
    assert_empty json["recentFailedQuestions"]
    assert_equal false, json["hasMoreQuestions"]
    assert_equal 0, hydrated["UserAnswer"]
    assert_equal 0, hydrated["Answer"]
  end

  test "zero failed questions returns empty summary without hydrating UserAnswer records" do
    UserAnswer.create!(user: @user, question: @question, answer: @right)

    hydrated = Hash.new(0)
    subscriber = ActiveSupport::Notifications.subscribe("instantiation.active_record") do |*, payload|
      hydrated[payload[:class_name]] += payload[:record_count]
    end

    begin
      get "/v2/errors/summary", headers: @headers
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_response :success
    json = JSON.parse(response.body)
    assert_equal 0, json["totalFailedCount"]
    assert_equal 0, json["totalSpecialtiesCount"]
    assert_empty json["mostFailedSpecialties"]
    assert_empty json["recentFailedQuestions"]
    assert_equal false, json["hasMoreQuestions"]
    assert_equal 0, hydrated["UserAnswer"]
  end

  test "aggregates clinical_case category fallback in mostFailedSpecialties and excludes uncategorized questions from specialty counts" do
    case_category = Category.create!(name: "Neurología #{SecureRandom.hex(2)}")
    clinical_case = ClinicalCase.create!(name: "Caso EVC", description: "Déficit focal agudo", category: case_category)

    2.times do |i|
      cq = Question.create!(text: "Caso pregunta #{i}", clinical_case: clinical_case)
      cw = cq.answers.create!(text: "Mal #{i}", is_correct: false)
      cq.answers.create!(text: "Bien #{i}", is_correct: true)
      UserAnswer.create!(user: @user, question: cq, answer: cw)
    end

    # Standalone categorized question
    UserAnswer.create!(user: @user, question: @question, answer: @wrong)

    # Uncategorized question (no direct category and no clinical_case)
    uncat_q = Question.create!(text: "Pregunta sin categoría", category: @category)
    uncat_w = uncat_q.answers.create!(text: "Mal", is_correct: false)
    uncat_q.answers.create!(text: "Bien", is_correct: true)
    uncat_q.update_column(:category_id, nil)
    UserAnswer.create!(user: @user, question: uncat_q, answer: uncat_w)

    get "/v2/errors/summary", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 4, json["totalFailedCount"]
    assert_equal 2, json["totalSpecialtiesCount"]
    assert_equal [
      { "id" => "esp#{case_category.id}", "name" => case_category.name, "count" => 2 },
      { "id" => "esp#{@category.id}", "name" => @category.name, "count" => 1 }
    ], json["mostFailedSpecialties"]

    uncat_entry = json["recentFailedQuestions"].find { |item| item["id"] == "q#{uncat_q.id}" }
    assert_not_nil uncat_entry
    assert_nil uncat_entry["specialty"]
    assert_nil uncat_entry["category_id"]
  end

  test "hydrates only the requested page slice rather than full UserAnswer history" do
    # 20 correct-only questions (20 UserAnswers)
    20.times do |i|
      q = Question.create!(text: "Correcta #{i}", category: @category)
      q.answers.create!(text: "Mal", is_correct: false)
      r = q.answers.create!(text: "Bien", is_correct: true)
      UserAnswer.create!(user: @user, question: q, answer: r)
    end

    # 10 retried-and-recovered questions (20 UserAnswers)
    10.times do |i|
      q = Question.create!(text: "Recuperada #{i}", category: @category)
      w = q.answers.create!(text: "Mal", is_correct: false)
      r = q.answers.create!(text: "Bien", is_correct: true)
      UserAnswer.create!(user: @user, question: q, answer: w, created_at: 2.minutes.ago)
      UserAnswer.create!(user: @user, question: q, answer: r, created_at: 1.minute.ago)
    end

    # 15 failed-twice questions (30 UserAnswers, 15 unique failed)
    15.times do |i|
      q = Question.create!(text: "Fallada #{i}", category: @category)
      w = q.answers.create!(text: "Mal", is_correct: false)
      q.answers.create!(text: "Bien", is_correct: true)
      UserAnswer.create!(user: @user, question: q, answer: w, created_at: 2.minutes.ago)
      UserAnswer.create!(user: @user, question: q, answer: w, created_at: 1.minute.ago)
    end

    assert_equal 70, @user.user_answers.count

    hydrated = Hash.new(0)
    subscriber = ActiveSupport::Notifications.subscribe("instantiation.active_record") do |*, payload|
      hydrated[payload[:class_name]] += payload[:record_count]
    end

    begin
      get "/v2/errors/summary", params: { offset: 0, limit: 5 }, headers: @headers
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_response :success
    json = JSON.parse(response.body)
    assert_equal 15, json["totalFailedCount"]
    assert_equal 5, json["recentFailedQuestions"].length
    assert_equal true, json["hasMoreQuestions"]
    assert_equal 5, hydrated["UserAnswer"], "expected only the 5 paginated UserAnswer records to be hydrated"
    assert_equal 5, hydrated["Question"], "expected only the 5 paginated Question records to be hydrated"
  end
end
