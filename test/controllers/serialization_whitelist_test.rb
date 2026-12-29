require "test_helper"

# Lista blanca de atributos publicos en la serializacion de Question/Answer.
# Solo fixtures sinteticas, sin contenido real de examenes. Ver enarmapi#234.
class SerializationWhitelistTest < ActionDispatch::IntegrationTest
  fixtures :users, :categories

  INTERNAL_KEYS = %w[suggested_correct key_suggestion_justification key_confirmation_required].freeze

  setup do
    @admin_headers = admin_auth_headers(users(:admin))
    @player = users(:player_one)
    @player_headers = player_auth_headers(@player)
    @category = categories(:one)

    @case = ClinicalCase.create!(name: "Caso sintetico", description: "Descripcion sintetica",
                                 category: @category, status: :published)
    @question = Question.create!(text: "Pregunta sintetica", clinical_case: @case,
                                 key_confirmation_required: true, needs_review: true,
                                 key_suggestion_justification: "MARCADOR-SINTETICO-JUSTIFICACION")
    @answer = @question.answers.create!(text: "Opcion sintetica", suggested_correct: true,
                                        is_correct: false)
    @other = @question.answers.create!(text: "Otra opcion", is_correct: false)
    @exam = Exam.create!(name: "Examen sintetico", category: @category, active: true)
    @exam.exam_questions.create!(question: @question, position: 1)
    @user_exam = UserExam.create!(user: @player, exam: @exam, status: "in_progress",
                                  started_at: Time.current)
  end

  test "model serializable_hash only exposes public attributes" do
    assert_equal Question::PUBLIC_ATTRIBUTES.sort, @question.serializable_hash.keys.sort
    assert_equal Answer::PUBLIC_ATTRIBUTES.sort, @answer.serializable_hash.keys.sort
    assert_equal({}, Answer.serialization_options(reveal_solution: true))
    assert_equal({ only: Answer::PLAYER_PUBLIC_ATTRIBUTES }, Answer.serialization_options(reveal_solution: false))
    assert_equal Answer::PLAYER_PUBLIC_ATTRIBUTES.sort,
                 @answer.serializable_hash(Answer.serialization_options(reveal_solution: false)).keys.sort
    INTERNAL_KEYS.each do |key|
      assert_not_includes @question.serializable_hash.keys, key
      assert_not_includes @answer.serializable_hash.keys, key
    end
  end

  test "nested include hashes and methods are preserved by serializable_hash" do
    json = @question.as_json(include: { answers: { only: [ :id, :text ] } }, methods: [ :effective_category ])
    assert json.key?("answers"), "la asociacion pasada como Hash no debe perderse"
    assert_equal [ "id", "text" ], json["answers"].first.keys.sort
    assert json.key?("effective_category")
    INTERNAL_KEYS.each { |key| assert_not_includes json.keys, key }

    # Las claves string tambien se normalizan.
    json2 = @question.as_json("include" => [ :answers ], "only" => [ "id", "key_confirmation_required" ])
    assert json2.key?("answers")
    assert json2.key?("id")
    assert_not_includes json2.keys, "key_confirmation_required"
  end

  test "no player representation leaks the internal key fields" do
    [ "/exams", "/exams?page=1" ].each do |path|
      get path, headers: @player_headers, as: :json
      assert_response :success, path
      assert_no_internal_keys(response.body, path)
    end

    [ "/exams/#{@exam.id}", "/clinical_cases/#{@case.id}", "/user_exams/#{@user_exam.id}" ].each do |path|
      get path, headers: @player_headers, as: :json
      assert_response :success, path
      assert_no_internal_keys(response.body, path)
      assert_includes response.body, "Pregunta sintetica", "contrato de claves publicas: #{path}"
    end
  end

  test "player responses keep the nested shape the frontend consumes" do
    get "/clinical_cases/#{@case.id}", headers: @player_headers, as: :json
    assert_response :success
    body = JSON.parse(response.body)
    question = body["questions"].find { |q| q["id"] == @question.id }
    assert question["id"]
    assert_equal "Pregunta sintetica", question["text"]
    assert question["answers"].any?
    question["answers"].each do |answer|
      assert_equal Answer::PLAYER_PUBLIC_ATTRIBUTES.sort, answer.keys.sort
      assert_not answer.key?("is_correct"), "jugador no ve la clave en casos clinicos"
      assert_not answer.key?("description"), "jugador no ve la explicacion en casos clinicos"
    end

    get "/user_exams/#{@user_exam.id}", headers: @player_headers, as: :json
    assert_response :success
    eq = JSON.parse(response.body).dig("exam", "exam_questions").find { |e| e["question_id"] == @question.id }
    assert_equal "Pregunta sintetica", eq.dig("question", "text")
    eq.dig("question", "answers").each do |answer|
      assert_equal Answer::PLAYER_PUBLIC_ATTRIBUTES.sort, answer.keys.sort
      assert_not answer.key?("is_correct"), "jugador no ve la clave"
      assert_not answer.key?("description"), "jugador no ve la explicacion en simulacro en progreso"
    end
  end

  test "practice answers do not expose internal key fields" do
    # Pendiente: no se califica (#232).
    post "/player_answers",
         params: { user_answers: [ { question_id: @question.id, answer_id: @other.id } ] },
         headers: @player_headers, as: :json
    assert_response :unprocessable_content
    assert_no_internal_keys(response.body, "player_answers")

    # Confirmada: respuesta 201 sin campos internos.
    @answer.update_columns(is_correct: true)
    @question.update!(needs_review: false)
    post "/player_answers",
         params: { user_answers: [ { question_id: @question.id, answer_id: @answer.id } ] },
         headers: @player_headers, as: :json
    assert_response :created
    assert_no_internal_keys(response.body, "player_answers 201")
  end

  test "admin review path is the only place that exposes suggestions" do
    get "/exams/#{@exam.id}/review_answer_keys", headers: @admin_headers, as: :json
    assert_response :success
    body = JSON.parse(response.body)
    question = body["questions"].find { |q| q["id"] == @question.id }
    assert_equal "MARCADOR-SINTETICO-JUSTIFICACION", question["key_suggestion_justification"]
    assert question["answers"].any? { |a| a["suggested_correct"] }

    get "/exams/#{@exam.id}/review_answer_keys", headers: @player_headers, as: :json
    assert_response :forbidden
    assert_no_internal_keys(response.body, "review como jugador")
  end

  test "admin serializers keep the same public contract as players" do
    [ "/exams/#{@exam.id}", "/clinical_cases/#{@case.id}",
      "/questions", "/questions/#{@question.id}" ].each do |path|
      get path, headers: @admin_headers, as: :json
      assert_response :success, path
      assert_no_internal_keys(response.body, path)
    end
  end

  test "anonymous access to a question endpoint is unauthorized" do
    get "/questions/#{@question.id}", as: :json
    assert_response :unauthorized
  end

  private

  def assert_no_internal_keys(body, context)
    INTERNAL_KEYS.each do |key|
      assert_not_includes body, key, "#{key} no debe aparecer en #{context}"
    end
  end
end
