require "test_helper"

class UserExamsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :exams, :categories, :questions, :answers

  setup do
    @user = users(:admin)
    @exam = exams(:exam_one_urgencias)
    @auth_headers = admin_auth_headers(@user)
  end

  test "should get index" do
    get "/user_exams", headers: @auth_headers, as: :json
    assert_response :success
  end

  test "should create user_exam" do
    assert_difference("UserExam.count") do
      post "/user_exams", params: { exam_id: @exam.id }, headers: @auth_headers, as: :json
    end
    assert_response :created
  end

  test "player can start an active exam" do
    player = users(:player_one)
    exam = Exam.create!(name: "Activo", category: categories(:one), active: true)
    ExamQuestion.create!(exam: exam, question: questions(:one), points: 10, position: 1)

    assert_difference("UserExam.count") do
      post "/user_exams", params: { exam_id: exam.id }, headers: player_auth_headers(player), as: :json
    end
    assert_response :created
  end

  test "player cannot start an inactive exam" do
    player = users(:player_one)
    exam = Exam.create!(name: "Inactivo", category: categories(:one), active: false)

    assert_no_difference("UserExam.count") do
      post "/user_exams", params: { exam_id: exam.id }, headers: player_auth_headers(player), as: :json
    end
    assert_response :unprocessable_entity
  end

  test "player does not see is_correct when showing a user_exam" do
    player = users(:player_one)
    exam = Exam.create!(name: "Activo", category: categories(:one), active: true)
    ExamQuestion.create!(exam: exam, question: questions(:one), points: 10, position: 1)
    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)

    get "/user_exams/#{user_exam.id}", headers: player_auth_headers(player), as: :json

    assert_response :success
    assert_not_includes response.body, "is_correct", "player must not see which answer is correct"
  end

  test "player never sees key suggestions or justification in a user_exam" do
    player = users(:player_one)
    question = Question.create!(text: "Pregunta sugerida", category: categories(:one),
                                needs_review: true,
                                key_suggestion_justification: "JUSTIFICACION-SINTETICA")
    question.answers.create!(text: "Opcion", suggested_correct: true)
    exam = Exam.create!(name: "Con sugerencias", category: categories(:one), active: true)
    ExamQuestion.create!(exam: exam, question: question, position: 1)
    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)

    get "/user_exams/#{user_exam.id}", headers: player_auth_headers(player), as: :json

    assert_response :success
    refute_includes response.body, "JUSTIFICACION-SINTETICA"
    refute_includes response.body, "suggested_correct"
    refute_includes response.body, "key_suggestion_justification"
  end

  test "admin can see is_correct when showing a user_exam" do
    exam = Exam.create!(name: "Gestion", category: categories(:one), active: true)
    ExamQuestion.create!(exam: exam, question: questions(:one), points: 10, position: 1)
    user_exam = UserExam.create!(user: @user, exam: exam, status: "in_progress", started_at: Time.current)

    get "/user_exams/#{user_exam.id}", headers: @auth_headers, as: :json

    assert_response :success
    assert_includes response.body, "is_correct", "admin managing exams still sees correctness"
  end
end
