require "test_helper"

class UserExamsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :exams, :categories, :questions, :answers, :exam_questions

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

  test "an empty exam cannot be started or graded" do
    exam = Exam.create!(name: "Vacio", category: categories(:one), active: true)
    player = users(:player_one)

    assert_no_difference "UserExam.count" do
      post "/user_exams", params: { exam_id: exam.id }, headers: player_auth_headers(player), as: :json
    end
    assert_response :unprocessable_entity

    # Una sesion iniciada antes de quedar sin preguntas tampoco califica.
    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)
    patch "/user_exams/#{user_exam.id}", params: { answers: [] },
          headers: player_auth_headers(player), as: :json
    assert_response :unprocessable_entity
    assert_equal "in_progress", user_exam.reload.status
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
