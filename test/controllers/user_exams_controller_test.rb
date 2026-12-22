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

  test "player does not see is_correct or description when showing an in_progress user_exam" do
    player = users(:player_one)
    exam = Exam.create!(name: "Activo", category: categories(:one), active: true)
    ExamQuestion.create!(exam: exam, question: questions(:one), points: 10, position: 1)
    in_progress_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)

    get "/user_exams/#{in_progress_exam.id}", headers: player_auth_headers(player), as: :json

    assert_response :success
    answers = JSON.parse(response.body).dig("exam", "exam_questions").flat_map { |eq| eq.dig("question", "answers") }
    assert answers.any?
    answers.each do |answer|
      assert_equal %w[id question_id text], answer.keys.sort
      assert_not answer.key?("is_correct"), "player must not see which answer is correct"
      assert_not answer.key?("description"), "player must not see answer explanations while in_progress"
    end
  end

  test "player sees is_correct and description when showing a completed user_exam" do
    player = users(:player_one)
    exam = Exam.create!(name: "Completado", category: categories(:one), active: true)
    ExamQuestion.create!(exam: exam, question: questions(:one), points: 10, position: 1)
    completed_exam = UserExam.create!(
      user: player,
      exam: exam,
      status: "completed",
      started_at: 10.minutes.ago,
      completed_at: Time.current,
      score: 10
    )

    get "/user_exams/#{completed_exam.id}", headers: player_auth_headers(player), as: :json

    assert_response :success
    answers = JSON.parse(response.body).dig("exam", "exam_questions").flat_map { |eq| eq.dig("question", "answers") }
    assert answers.any?
    answers.each do |answer|
      assert answer.key?("is_correct"), "completed exam should reveal correctness"
      assert answer.key?("description"), "completed exam should reveal explanations"
    end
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

  test "admin can see is_correct and description when showing a user_exam" do
    exam = Exam.create!(name: "Gestion", category: categories(:one), active: true)
    ExamQuestion.create!(exam: exam, question: questions(:one), points: 10, position: 1)
    user_exam = UserExam.create!(user: @user, exam: exam, status: "in_progress", started_at: Time.current)

    get "/user_exams/#{user_exam.id}", headers: @auth_headers, as: :json

    assert_response :success
    answers = JSON.parse(response.body).dig("exam", "exam_questions").flat_map { |eq| eq.dig("question", "answers") }
    assert answers.any?
    answers.each do |answer|
      assert answer.key?("is_correct"), "admin managing exams still sees correctness"
      assert answer.key?("description"), "admin managing exams still sees explanations"
    end
  end

  test "completing an in-progress user_exam records answers, calculates score, and returns unlocked_achievements" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)
    eq_two = exam_questions(:eq_one_q_two)

    assert_difference("UserExamAnswer.count", 2) do
      patch "/user_exams/#{user_exam.id}",
            params: {
              answers: [
                { exam_question_id: eq_one.id, answer_id: answers(:one).id },
                { exam_question_id: eq_two.id, answer_id: answers(:four).id }
              ]
            },
            headers: player_auth_headers(player),
            as: :json
    end

    assert_response :success
    assert_equal "completed", user_exam.reload.status
    assert_equal 10, user_exam.score
    assert_equal 10, json_response["score"]
    assert_equal "completed", json_response.dig("user_exam", "status")
    assert_kind_of Array, json_response["unlocked_achievements"]
  end

  test "updating an already completed user_exam returns 422 without modifying answers or unlocking achievements" do
    player = users(:player_one)
    user_exam = UserExam.create!(
      user: player,
      exam: @exam,
      status: "completed",
      started_at: 10.minutes.ago,
      completed_at: Time.current,
      score: 10
    )
    eq_one = exam_questions(:eq_one_q_one)

    Achievements::UnlockService.expects(:new).never

    assert_no_difference("UserExamAnswer.count") do
      patch "/user_exams/#{user_exam.id}",
            params: {
              answers: [ { exam_question_id: eq_one.id, answer_id: answers(:one).id } ]
            },
            headers: player_auth_headers(player),
            as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "Este examen ya ha sido completado", json_response["error"]
    assert_equal 10, user_exam.reload.score
  end

  test "update re-checks completed status inside with_lock when another request completes first" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)

    # Simula que otra transaccion completo el examen antes de adquirir el lock de fila.
    UserExam.define_method(:with_lock) do |lock = true, &block|
      UserExam.where(id: id).update_all(status: "completed", completed_at: Time.current, score: 10)
      super(lock, &block)
    end

    Achievements::UnlockService.expects(:new).never

    assert_no_difference("UserExamAnswer.count") do
      patch "/user_exams/#{user_exam.id}",
            params: {
              answers: [ { exam_question_id: eq_one.id, answer_id: answers(:one).id } ]
            },
            headers: player_auth_headers(player),
            as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "Este examen ya ha sido completado", json_response["error"]
    assert_equal "completed", user_exam.reload.status
  ensure
    UserExam.remove_method(:with_lock) if UserExam.instance_methods(false).include?(:with_lock)
  end

  test "malformed answers array elements return 422 without leaking Ruby exception details" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)

    assert_no_difference("UserExamAnswer.count") do
      patch "/user_exams/#{user_exam.id}",
            params: { answers: [ "not-a-hash" ] },
            headers: player_auth_headers(player),
            as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "Formato de respuestas inválido", json_response["error"]
    assert_not_includes response.body, "NoMethodError"
    assert_not_includes response.body, "permit"
    assert_equal "in_progress", user_exam.reload.status
  end

  test "non-array answers payload returns 422 without leaking Ruby exception details" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)

    patch "/user_exams/#{user_exam.id}",
          params: { answers: "not-an-array" },
          headers: player_auth_headers(player),
          as: :json

    assert_response :unprocessable_entity
    assert_equal "Formato de respuestas inválido", json_response["error"]
    assert_not_includes response.body, "NoMethodError"
    assert_equal "in_progress", user_exam.reload.status
  end

  test "duplicate answer database uniqueness error returns 422 without leaking SQL details" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)

    UserExamAnswer.any_instance.stubs(:save!).raises(ActiveRecord::RecordNotUnique.new("Duplicate entry '1-1' for key 'idx_user_exam_answers'"))

    patch "/user_exams/#{user_exam.id}",
          params: {
            answers: [ { exam_question_id: eq_one.id, answer_id: answers(:one).id } ]
          },
          headers: player_auth_headers(player),
          as: :json

    assert_response :unprocessable_entity
    assert_equal "Respuesta duplicada para una pregunta de este examen", json_response["error"]
    assert_not_includes response.body, "Duplicate entry"
    assert_equal "in_progress", user_exam.reload.status
  end

  test "unexpected internal error during update returns generic HTTP 500 JSON without leaking e.message" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)

    UserExam.any_instance.stubs(:calculate_score).raises(RuntimeError.new("sensitive internal failure detail"))

    patch "/user_exams/#{user_exam.id}",
          params: {
            answers: [ { exam_question_id: eq_one.id, answer_id: answers(:one).id } ]
          },
          headers: player_auth_headers(player),
          as: :json

    assert_response :internal_server_error
    assert_equal({ "error" => "Error interno del servidor" }, json_response)
    assert_not_includes response.body, "sensitive internal failure detail"
    assert_not_includes response.body, "Ocurrió un error al procesar el examen"
    assert_equal "in_progress", user_exam.reload.status
  end

  test "saves and restores draft progress without exposing answer keys while in_progress" do
    player = users(:player_one)
    @exam.update!(time_limit: 30)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)
    eq_two = exam_questions(:eq_one_q_two)

    patch "/user_exams/#{user_exam.id}/progress",
          params: {
            answers: { eq_one.id.to_s => answers(:one).id },
            flagged_question_ids: [ eq_two.id ],
            current_question_index: 1,
            elapsed_seconds: 45
          },
          headers: player_auth_headers(player),
          as: :json

    assert_response :success
    assert_equal({ eq_one.id.to_s => answers(:one).id }, json_response["draft_answers"])
    assert_equal [ eq_two.id ], json_response["flagged_question_ids"]
    assert_equal 1, json_response["current_question_index"]
    assert json_response["remaining_seconds"].is_a?(Integer)
    assert_not json_response.key?("results")
    assert_not_includes response.body, "is_correct"

    get "/user_exams/#{user_exam.id}", headers: player_auth_headers(player), as: :json
    assert_response :success
    assert_equal({ eq_one.id.to_s => answers(:one).id }, json_response["draft_answers"])
    assert_equal [ eq_two.id ], json_response["flagged_question_ids"]
    assert_equal 1, json_response["current_question_index"]
    assert_not json_response.key?("results")
    shown_answers = json_response.dig("exam", "exam_questions").flat_map { |eq| eq.dig("question", "answers") }
    shown_answers.each do |ans|
      assert_not ans.key?("is_correct")
      assert_not ans.key?("description")
    end

    get "/user_exams", headers: player_auth_headers(player), as: :json
    assert_response :success
    entry = json_response.find { |item| item["id"] == user_exam.id }
    assert_not_nil entry
    assert_equal 1, entry["answered_count"]
    assert_equal 2, entry["questions_count"]
    assert_equal [ eq_two.id ], entry["flagged_question_ids"]
  end

  test "progress rejects another user's exam, invalid question/answer ids, completed exams, and expired exams" do
    player = users(:player_one)
    other_player = users(:player_two)
    @exam.update!(time_limit: 30)
    eq_one = exam_questions(:eq_one_q_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)

    # Multi-user isolation
    patch "/user_exams/#{user_exam.id}/progress",
          params: { answers: { eq_one.id.to_s => answers(:one).id } },
          headers: player_auth_headers(other_player),
          as: :json
    assert_response :not_found
    assert_equal({}, user_exam.reload.normalized_draft_answers)

    # Answer belonging to wrong question
    patch "/user_exams/#{user_exam.id}/progress",
          params: { answers: { eq_one.id.to_s => answers(:three).id } },
          headers: player_auth_headers(player),
          as: :json
    assert_response :unprocessable_entity
    assert_equal({}, user_exam.reload.normalized_draft_answers)

    # Invalid flagged question id
    patch "/user_exams/#{user_exam.id}/progress",
          params: { flagged_question_ids: [ 999_999 ] },
          headers: player_auth_headers(player),
          as: :json
    assert_response :unprocessable_entity

    # Expired exam based on authoritative server started_at + time_limit
    travel(@exam.time_limit.minutes + 5.seconds) do
      patch "/user_exams/#{user_exam.id}/progress",
            params: { answers: { eq_one.id.to_s => answers(:one).id } },
            headers: player_auth_headers(player),
            as: :json
      assert_response :unprocessable_entity
      assert_equal true, json_response["expired"]
      assert_equal 0, json_response["remaining_seconds"]
    end

    # Completed exam cannot accept draft progress
    user_exam.update!(status: "completed", completed_at: Time.current, score: 0)
    patch "/user_exams/#{user_exam.id}/progress",
          params: { answers: { eq_one.id.to_s => answers(:one).id } },
          headers: player_auth_headers(player),
          as: :json
    assert_response :unprocessable_entity
    assert_equal "Este examen ya ha sido completado", json_response["error"]
  end

  test "completing an exam returns per-question graded results with explanations including unanswered questions" do
    player = users(:player_one)
    correct_one = answers(:one)
    correct_one.update!(text: "Respuesta correcta 1", description: "Explicación clínica de prueba")
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: 2.minutes.ago)
    eq_one = exam_questions(:eq_one_q_one)
    eq_two = exam_questions(:eq_one_q_two)

    # Answer only question 1 (incorrectly with answers(:two)), leave question 2 unanswered
    patch "/user_exams/#{user_exam.id}",
          params: {
            answers: [
              { exam_question_id: eq_one.id, answer_id: answers(:two).id }
            ]
          },
          headers: player_auth_headers(player),
          as: :json

    assert_response :success
    assert_equal 0, json_response["correct_answers_count"]
    assert_equal 2, json_response["incorrect_answers_count"]
    assert_equal 1, json_response["unanswered_count"]
    assert_equal 2, json_response["total_questions"]
    assert_equal 25, json_response["max_score"]

    results = json_response["results"]
    assert_equal 2, results.size
    first = results.find { |r| r["exam_question_id"] == eq_one.id }
    second = results.find { |r| r["exam_question_id"] == eq_two.id }

    assert_equal false, first["is_correct"]
    assert_equal false, first["unanswered"]
    assert_equal answers(:two).id, first["selected_answer_id"]
    assert_equal correct_one.id, first["correct_answer_id"]
    assert_equal correct_one.text, first["correct_answer_text"]
    assert_equal "Explicación clínica de prueba", first["explanation"]

    assert_equal false, second["is_correct"]
    assert_equal true, second["unanswered"]
    assert_nil second["selected_answer_id"]
    assert_equal answers(:three).id, second["correct_answer_id"]

    # Revisiting GET /user_exams/:id also returns full graded results
    get "/user_exams/#{user_exam.id}", headers: player_auth_headers(player), as: :json
    assert_response :success
    assert_equal 2, json_response["results"].size
    assert_equal 0, json_response["correct_answers_count"]
    assert_equal 2, json_response["incorrect_answers_count"]
  end

  test "completing an exam with empty answers array succeeds for timed auto-submit" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: 1.minute.ago)

    patch "/user_exams/#{user_exam.id}",
          params: { answers: [] },
          headers: player_auth_headers(player),
          as: :json

    assert_response :success
    assert_equal "completed", user_exam.reload.status
    assert_equal 0, json_response["score"]
    assert_equal 2, json_response["unanswered_count"]
  end
end
