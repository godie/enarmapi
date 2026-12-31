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
    assert_response :unprocessable_content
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
    assert_response :unprocessable_content

    # Una sesion iniciada antes de quedar sin preguntas tampoco califica.
    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)
    patch "/user_exams/#{user_exam.id}", params: { answers: [] },
          headers: player_auth_headers(player), as: :json
    assert_response :unprocessable_content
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

    assert_response :unprocessable_content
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

    assert_response :unprocessable_content
    assert_equal "Este examen ya ha sido completado", json_response["error"]
    assert_equal "completed", user_exam.reload.status
  ensure
    UserExam.remove_method(:with_lock) if UserExam.instance_methods(false).include?(:with_lock)
  end

  test "malformed answers array elements return 422 without leaking Ruby exception details" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    UserExam.any_instance.expects(:with_lock).never

    assert_no_difference("UserExamAnswer.count") do
      patch "/user_exams/#{user_exam.id}",
            params: { answers: [ "not-a-hash" ] },
            headers: player_auth_headers(player),
            as: :json
    end

    assert_response :unprocessable_content
    assert_equal "Formato de respuestas inválido", json_response["error"]
    assert_not_includes response.body, "NoMethodError"
    assert_not_includes response.body, "permit"
    assert_equal "in_progress", user_exam.reload.status
  end

  test "malformed answers payload is validated before the completed exam check" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "completed",
                                 started_at: Time.current, completed_at: Time.current)
    UserExam.any_instance.expects(:with_lock).never

    patch "/user_exams/#{user_exam.id}",
          params: { answers: [ "not-a-hash" ] },
          headers: player_auth_headers(player), as: :json

    assert_response :unprocessable_content
    assert_equal "Formato de respuestas inválido", json_response["error"]
  end

  test "malformed answers payload is validated before the unavailable exam check" do
    player = users(:player_one)
    empty_exam = Exam.create!(name: "Vacio", category: categories(:one), active: true)
    user_exam = UserExam.create!(user: player, exam: empty_exam, status: "in_progress",
                                 started_at: Time.current)
    UserExam.any_instance.expects(:with_lock).never

    patch "/user_exams/#{user_exam.id}",
          params: { answers: [ "not-a-hash" ] },
          headers: player_auth_headers(player), as: :json

    assert_response :unprocessable_content
    assert_equal "Formato de respuestas inválido", json_response["error"]
    assert_equal "in_progress", user_exam.reload.status
  end

  test "non-array answers payload returns 422 without leaking Ruby exception details" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)

    patch "/user_exams/#{user_exam.id}",
          params: { answers: "not-an-array" },
          headers: player_auth_headers(player),
          as: :json

    assert_response :unprocessable_content
    assert_equal "Formato de respuestas inválido", json_response["error"]
    assert_not_includes response.body, "NoMethodError"
    assert_equal "in_progress", user_exam.reload.status
  end

  test "duplicate answer database uniqueness error returns 422 without leaking SQL details" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)

    UserExamAnswer.stubs(:insert_all!).raises(ActiveRecord::RecordNotUnique.new("Duplicate entry '1-1' for key 'idx_user_exam_answers'"))

    patch "/user_exams/#{user_exam.id}",
          params: {
            answers: [ { exam_question_id: eq_one.id, answer_id: answers(:one).id } ]
          },
          headers: player_auth_headers(player),
          as: :json

    assert_response :unprocessable_content
    assert_equal "Respuesta duplicada para una pregunta de este examen", json_response["error"]
    assert_equal "duplicate_answer", json_response["error_code"]
    assert_not_includes response.body, "Duplicate entry"
    assert_equal "in_progress", user_exam.reload.status
  end

  test "duplicate exam_question_id in the same payload hits unique index, rolls back, and returns 422" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)

    assert_no_difference("UserExamAnswer.count") do
      patch "/user_exams/#{user_exam.id}",
            params: {
              answers: [
                { exam_question_id: eq_one.id, answer_id: answers(:one).id },
                { exam_question_id: eq_one.id, answer_id: answers(:two).id }
              ]
            },
            headers: player_auth_headers(player),
            as: :json
    end

    assert_response :unprocessable_content
    assert_equal "Respuesta duplicada para una pregunta de este examen", json_response["error"]
    assert_equal "duplicate_answer", json_response["error_code"]
    assert_equal "in_progress", user_exam.reload.status
  end

  test "empty answers array skips bulk insert and completes exam with score 0" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)

    UserExamAnswer.expects(:insert_all!).never

    assert_no_difference("UserExamAnswer.count") do
      patch "/user_exams/#{user_exam.id}",
            params: { answers: [] },
            headers: player_auth_headers(player),
            as: :json
    end

    assert_response :success
    assert_equal "completed", user_exam.reload.status
    assert_equal 0, user_exam.score
    assert_equal 0, json_response["score"]
  end

  test "answer_id belonging to a different question returns 404 and rolls back" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)
    answer_from_other_question = answers(:four)

    assert_no_difference("UserExamAnswer.count") do
      patch "/user_exams/#{user_exam.id}",
            params: {
              answers: [ { exam_question_id: eq_one.id, answer_id: answer_from_other_question.id } ]
            },
            headers: player_auth_headers(player),
            as: :json
    end

    assert_response :not_found
    assert_equal "record_not_found", json_response["error_code"]
    assert_equal "in_progress", user_exam.reload.status
  end

  test "non-integer or missing answer IDs return 404 and roll back" do
    player = users(:player_one)
    user_exam = UserExam.create!(user: player, exam: @exam, status: "in_progress", started_at: Time.current)
    eq_one = exam_questions(:eq_one_q_one)

    [
      { exam_question_id: "abc", answer_id: answers(:one).id },
      { exam_question_id: eq_one.id, answer_id: nil }
    ].each do |bad_entry|
      assert_no_difference("UserExamAnswer.count") do
        patch "/user_exams/#{user_exam.id}",
              params: { answers: [ bad_entry ] },
              headers: player_auth_headers(player),
              as: :json
      end

      assert_response :not_found
      assert_equal "record_not_found", json_response["error_code"]
      assert_equal "in_progress", user_exam.reload.status
    end
  end

  test "GET /user_exams/:id executes a constant number of SQL queries regardless of question count" do
    player = users(:player_one)
    headers = player_auth_headers(player)

    small_exam, _small_payload = build_exam_with_questions(5, player: player)
    large_exam, _large_payload = build_exam_with_questions(25, player: player)

    small_queries = count_sql_queries do
      get "/user_exams/#{small_exam.id}", headers: headers, as: :json
    end
    assert_response :success
    assert_equal 5, json_response.dig("exam", "exam_questions").size

    large_queries = count_sql_queries do
      get "/user_exams/#{large_exam.id}", headers: headers, as: :json
    end
    assert_response :success
    assert_equal 25, json_response.dig("exam", "exam_questions").size

    assert_equal small_queries, large_queries, "Expected constant SQL query count for show regardless of question count"
    assert_operator large_queries, :<=, 7
  end

  test "GET /user_exams/:id includes clinical_case with image_url without moderation fields and keeps answers hidden while in_progress" do
    player = users(:player_one)
    category = categories(:one)
    case_with_image = ClinicalCase.create!(
      name: "Neumonía adquirida en la comunidad",
      description: "Paciente masculino de 64 años con fiebre y tos productiva.",
      category: category,
      status: :published,
      user: users(:admin),
      moderation_notes: "Nota interna de moderación",
      rejection_reason: "Motivo interno"
    )
    case_with_image.image.attach(io: StringIO.new("PNGDATA"), filename: "rx-torax.png", content_type: "image/png")

    case_without_image = ClinicalCase.create!(
      name: "Caso sin imagen",
      description: "Descripción clínica sin radiografía.",
      category: category,
      status: :published
    )

    q_with_image = Question.create!(text: "¿Diagnóstico más probable?", clinical_case: case_with_image, status: :published)
    Answer.create!(question: q_with_image, text: "Neumonía", is_correct: true, description: "Explicación secreta")
    Answer.create!(question: q_with_image, text: "Bronquitis", is_correct: false, description: "Incorrecta")

    q_without_image = Question.create!(text: "¿Conducta inicial?", clinical_case: case_without_image, status: :published)
    Answer.create!(question: q_without_image, text: "Hidratación", is_correct: true, description: "Expl")

    q_standalone = Question.create!(text: "Pregunta independiente", category: category, status: :published)
    Answer.create!(question: q_standalone, text: "Opción única", is_correct: true, description: "Expl")

    exam = Exam.create!(name: "Simulacro con viñetas", category: category, active: true)
    ExamQuestion.create!(exam: exam, question: q_with_image, points: 1, position: 1)
    ExamQuestion.create!(exam: exam, question: q_without_image, points: 1, position: 2)
    ExamQuestion.create!(exam: exam, question: q_standalone, points: 1, position: 3)

    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)

    get "/user_exams/#{user_exam.id}", headers: player_auth_headers(player), as: :json
    assert_response :success

    exam_questions = json_response.dig("exam", "exam_questions").sort_by { |eq| eq["position"] }
    assert_equal 3, exam_questions.size

    first_case = exam_questions[0].dig("question", "clinical_case")
    assert_equal %w[description id image_url name], first_case.keys.sort
    assert_equal case_with_image.id, first_case["id"]
    assert_equal "Neumonía adquirida en la comunidad", first_case["name"]
    assert_equal "Paciente masculino de 64 años con fiebre y tos productiva.", first_case["description"]
    assert_match %r{\Ahttps?://}, first_case["image_url"]
    assert_not first_case.key?("moderation_notes")
    assert_not first_case.key?("rejection_reason")
    assert_not first_case.key?("author")

    second_case = exam_questions[1].dig("question", "clinical_case")
    assert_equal case_without_image.id, second_case["id"]
    assert_equal "Caso sin imagen", second_case["name"]
    assert_nil second_case["image_url"]

    assert_nil exam_questions[2].dig("question", "clinical_case")

    exam_questions.flat_map { |eq| eq.dig("question", "answers") }.each do |answer|
      assert_not answer.key?("is_correct")
      assert_not answer.key?("description")
    end
  end

  test "player does not see another author's pending or rejected clinical_case in user_exam show" do
    player = users(:player_one)
    other = users(:admin)
    category = categories(:one)

    [ :pending, :rejected ].each do |status|
      clinical_case = ClinicalCase.create!(
        name: "Caso ajeno #{status}",
        description: "Viñeta de otro autor no visible",
        category: category,
        status: status,
        user: other,
        rejection_reason: status == :rejected ? "No cumple criterios" : nil
      )
      question = Question.create!(text: "Pregunta del caso #{status}", clinical_case: clinical_case, status: :published)
      Answer.create!(question: question, text: "Respuesta", is_correct: true)
      exam = Exam.create!(name: "Examen caso ajeno #{status}", category: category, active: true)
      ExamQuestion.create!(exam: exam, question: question, points: 1, position: 1)
      user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)

      get "/user_exams/#{user_exam.id}", headers: player_auth_headers(player), as: :json
      assert_response :success, "fallo para caso #{status}"

      assert_nil json_response.dig("exam", "exam_questions", 0, "question", "clinical_case"),
                 "el caso #{status} de otro autor no debe exponerse en el intento del jugador"
    end
  end

  test "GET /user_exams/:id executes constant SQL queries when questions include clinical_cases with attached images" do
    player = users(:player_one)
    headers = player_auth_headers(player)

    small_exam = build_exam_with_case_questions(3, player: player)
    large_exam = build_exam_with_case_questions(12, player: player)

    small_queries = count_sql_queries do
      get "/user_exams/#{small_exam.id}", headers: headers, as: :json
    end
    assert_response :success
    assert_equal 3, json_response.dig("exam", "exam_questions").size
    assert json_response.dig("exam", "exam_questions").all? { |eq| eq.dig("question", "clinical_case", "image_url").present? }

    large_queries = count_sql_queries do
      get "/user_exams/#{large_exam.id}", headers: headers, as: :json
    end
    assert_response :success
    assert_equal 12, json_response.dig("exam", "exam_questions").size
    assert json_response.dig("exam", "exam_questions").all? { |eq| eq.dig("question", "clinical_case", "image_url").present? }

    assert_equal small_queries, large_queries, "Expected constant SQL query count with clinical_case images"
  end

  test "PATCH /user_exams/:id executes a constant number of SQL queries regardless of answer count" do
    player = users(:player_one)
    headers = player_auth_headers(player)

    small_exam, small_payload = build_exam_with_questions(5, player: player)
    large_exam, large_payload = build_exam_with_questions(25, player: player)

    # Stub achievements service so query count isolates the controller's exam grading path
    Achievements::UnlockService.any_instance.stubs(:call).returns([])

    small_queries = count_sql_queries do
      patch "/user_exams/#{small_exam.id}", params: { answers: small_payload }, headers: headers, as: :json
    end
    assert_response :success
    assert_equal 5, small_exam.reload.score

    large_queries = count_sql_queries do
      patch "/user_exams/#{large_exam.id}", params: { answers: large_payload }, headers: headers, as: :json
    end
    assert_response :success
    assert_equal 25, large_exam.reload.score

    assert_equal small_queries, large_queries, "Expected constant SQL query count for update regardless of answer count"
    assert_operator large_queries, :<=, 15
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
    assert_equal({ "error" => "Error interno del servidor", "error_code" => "internal_error" }, json_response)
    assert_not_includes response.body, "sensitive internal failure detail"
    assert_not_includes response.body, "Ocurrió un error al procesar el examen"
    assert_equal "in_progress", user_exam.reload.status
  end

  private

  def build_exam_with_questions(count, player:)
    category = categories(:one)
    exam = Exam.create!(name: "Query Count Exam #{count}", category: category, active: false)
    payload = count.times.map do |i|
      question = Question.create!(text: "Question #{count}-#{i}", category: category, status: :published)
      correct_answer = Answer.create!(question: question, text: "Correct #{i}", is_correct: true, description: "Expl")
      Answer.create!(question: question, text: "Wrong #{i}", is_correct: false, description: "Expl")
      eq = ExamQuestion.create!(exam: exam, question: question, points: 1, position: i + 1)
      { exam_question_id: eq.id, answer_id: correct_answer.id }
    end
    exam.update!(active: true)
    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)
    [ user_exam, payload ]
  end

  def build_exam_with_case_questions(count, player:)
    category = categories(:one)
    exam = Exam.create!(name: "Case Query Count Exam #{count}", category: category, active: false)
    count.times do |i|
      clinical_case = ClinicalCase.create!(
        name: "Caso #{count}-#{i}",
        description: "Viñeta #{count}-#{i}",
        category: category,
        status: :published
      )
      clinical_case.image.attach(io: StringIO.new("PNGDATA-#{i}"), filename: "case-#{i}.png", content_type: "image/png")
      question = Question.create!(text: "Case Question #{count}-#{i}", clinical_case: clinical_case, status: :published)
      Answer.create!(question: question, text: "Correct #{i}", is_correct: true, description: "Expl")
      Answer.create!(question: question, text: "Wrong #{i}", is_correct: false, description: "Expl")
      ExamQuestion.create!(exam: exam, question: question, points: 1, position: i + 1)
    end
    exam.update!(active: true)
    UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)
  end

  def count_sql_queries(&block)
    ActiveRecord::Base.connection_pool.with_connection(&:clear_query_cache)
    count = 0
    callback = lambda do |_name, _start, _finish, _id, payload|
      next if payload[:name] == "SCHEMA" || payload[:cached]
      next if payload[:sql].match?(/\A(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE SAVEPOINT)/i)

      count += 1
    end

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
    count
  end
end
