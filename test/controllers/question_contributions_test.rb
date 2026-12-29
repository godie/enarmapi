require "test_helper"

# Contribucion de una pregunta a un caso publicado y su moderacion admin.
# Solo datos sinteticos. Ver enarmapi#192.
class QuestionContributionsTest < ActionDispatch::IntegrationTest
  fixtures :users, :categories

  setup do
    @player = users(:player_one)
    @player_headers = player_auth_headers(@player)
    @admin_headers = admin_auth_headers(users(:admin))
    @case = ClinicalCase.create!(name: "Caso publicado", description: "Descripcion",
                                 category: categories(:one), status: :published)
  end

  def contribution_params(text = "Pregunta sintetica")
    { question: { text: text,
                  answers_attributes: {
                    "0" => { text: "Opcion A" },
                    "1" => { text: "Opcion B" },
                    "2" => { text: "Opcion C" },
                    "3" => { text: "Opcion D" }
                  } } }
  end

  test "player contributes a pending question with no correct answer and sees it in their contributions" do
    assert_difference("Question.count", 1) do
      post "/clinical_cases/#{@case.id}/question_contributions",
           params: contribution_params, headers: @player_headers, as: :json
    end
    assert_response :created

    question = Question.order(:id).last
    assert_equal "pending", question.status
    assert question.needs_review
    assert question.key_confirmation_required
    assert_equal @player.id, question.user_id
    assert_equal 4, question.answers.count
    assert_empty question.answers.where(is_correct: true), "nunca se fija clave desde la contribución"

    get "/users/me/contributions", headers: @player_headers, as: :json
    assert_response :success
    row = JSON.parse(response.body)["question_contributions"].first
    assert_equal question.id, row["id"]
    assert_equal "Pregunta sintetica", row["question_text"]
    assert_equal "pending", row["status"]
  end

  test "pending question is hidden from players until approved" do
    post "/clinical_cases/#{@case.id}/question_contributions",
         params: contribution_params, headers: @player_headers, as: :json
    question = Question.order(:id).last

    get "/clinical_cases/#{@case.id}", headers: @player_headers, as: :json
    assert_response :success
    assert_not_includes response.body, "Pregunta sintetica"

    correct = question.answers.order(:id).first
    post "/v2/admin/question_contributions/#{question.id}/approve",
         params: { correct_answer_id: correct.id }, headers: @admin_headers, as: :json
    assert_response :success
    assert_equal({ "id" => question.id, "status" => "published" }, JSON.parse(response.body))
    assert_equal "published", question.reload.status
    assert correct.reload.is_correct
    assert_equal 1, question.answers.where(is_correct: true).count
    assert_not question.needs_review

    get "/clinical_cases/#{@case.id}", headers: @player_headers, as: :json
    assert_response :success
    assert_includes response.body, "Pregunta sintetica"
  end

  test "approve requires a valid correct answer id and reject requires a reason" do
    post "/clinical_cases/#{@case.id}/question_contributions",
         params: contribution_params, headers: @player_headers, as: :json
    question = Question.order(:id).last
    foreign = Question.create!(text: "Otra", category: categories(:one)).answers.create!(text: "Ajena")

    [ nil, 999999999, foreign.id ].each do |bad_id|
      post "/v2/admin/question_contributions/#{question.id}/approve",
           params: { correct_answer_id: bad_id }, headers: @admin_headers, as: :json
      assert_response :unprocessable_content
      assert_equal({ "error" => "La contribución no tiene una clave de respuesta válida", "error_code" => "invalid_key" },
                   JSON.parse(response.body))
      assert_equal "pending", question.reload.status
      assert_empty question.answers.where(is_correct: true)
    end

    post "/v2/admin/question_contributions/#{question.id}/reject",
         params: { rejection_reason: "   " }, headers: @admin_headers, as: :json
    assert_response :unprocessable_content
    assert_equal({ "errors" => [ "No se pudo completar la moderación" ] }, JSON.parse(response.body))

    post "/v2/admin/question_contributions/#{question.id}/reject",
         params: { rejection_reason: "Contenido duplicado" }, headers: @admin_headers, as: :json
    assert_response :success
    assert_equal({ "id" => question.id, "status" => "rejected" }, JSON.parse(response.body))
    assert_equal "rejected", question.reload.status
    assert_equal "Contenido duplicado", question.rejection_reason

    get "/users/me/contributions", headers: @player_headers, as: :json
    assert_equal "Contenido duplicado",
                 JSON.parse(response.body)["question_contributions"].first["rejection_reason"]
  end

  test "double moderation and player access are blocked with neutral errors" do
    post "/clinical_cases/#{@case.id}/question_contributions",
         params: contribution_params, headers: @player_headers, as: :json
    question = Question.order(:id).last
    correct = question.answers.order(:id).first

    post "/v2/admin/question_contributions/#{question.id}/approve",
         params: { correct_answer_id: correct.id }, headers: @player_headers, as: :json
    assert_response :forbidden

    post "/v2/admin/question_contributions/#{question.id}/approve", as: :json
    assert_response :unauthorized

    post "/v2/admin/question_contributions/#{question.id}/approve",
         params: { correct_answer_id: correct.id }, headers: @admin_headers, as: :json
    assert_response :success

    post "/v2/admin/question_contributions/#{question.id}/reject",
         params: { rejection_reason: "Tarde" }, headers: @admin_headers, as: :json
    assert_response :not_found
    assert_equal({ "error" => "Contribución no encontrada" }, JSON.parse(response.body))
    assert_equal "published", question.reload.status
  end

  test "rejected questions are hidden from players and blocked in practice" do
    post "/clinical_cases/#{@case.id}/question_contributions",
         params: contribution_params, headers: @player_headers, as: :json
    question = Question.order(:id).last
    answer = question.answers.order(:id).first

    post "/v2/admin/question_contributions/#{question.id}/reject",
         params: { rejection_reason: "Duplicada" }, headers: @admin_headers, as: :json
    assert_response :success

    get "/clinical_cases/#{@case.id}", headers: @player_headers, as: :json
    assert_response :success
    assert_not_includes response.body, "Pregunta sintetica"

    post "/user_answers", params: { user_answers: [ { question_id: question.id, answer_id: answer.id } ] },
         headers: @player_headers, as: :json
    assert_response :unprocessable_content
  end

  test "pending questions inside a published case are blocked in practice" do
    post "/clinical_cases/#{@case.id}/question_contributions",
         params: contribution_params, headers: @player_headers, as: :json
    question = Question.order(:id).last
    answer = question.answers.order(:id).first

    post "/user_answers", params: { user_answers: [ { question_id: question.id, answer_id: answer.id } ] },
         headers: @player_headers, as: :json
    assert_response :unprocessable_content
  end

  test "malformed answers_attributes, too many or too long options return 422 not 500" do
    payloads = [
      { question: "texto" },
      { question: { text: "Q", answers_attributes: [ "no-es-hash", { text: "B" } ] } },
      { question: { text: "Q", answers_attributes: [ { text: "A" }, { text: "B" },
                                                      { text: "C" }, { text: "D" }, { text: "E" } ] } },
      { question: { text: "x" * 1001, answers_attributes: [ { text: "A" }, { text: "B" } ] } },
      { question: { text: "Q", answers_attributes: [ { text: "x" * 501 }, { text: "B" } ] } }
    ]
    payloads.each do |payload|
      assert_no_difference("Question.count") do
        post "/clinical_cases/#{@case.id}/question_contributions",
             params: payload, headers: @player_headers, as: :json
      end
      assert_response :unprocessable_content, "payload=#{payload.inspect}"
    end
  end

  test "an array of answers_attributes is accepted" do
    payload = { question: { text: "Pregunta con array",
                            answers_attributes: [ { text: "A" }, { text: "B" } ] } }
    assert_difference("Question.count", 1) do
      post "/clinical_cases/#{@case.id}/question_contributions",
           params: payload, headers: @player_headers, as: :json
    end
    assert_response :created
    assert_equal 2, Question.order(:id).last.answers.count
  end

  test "questions_count excludes pending and rejected questions for players" do
    # La fixture del caso ya tiene preguntas publicadas? Se crea una pendiente.
    post "/clinical_cases/#{@case.id}/question_contributions",
         params: contribution_params, headers: @player_headers, as: :json
    pending = Question.order(:id).last

    get "/clinical_cases", headers: @player_headers, as: :json
    assert_response :success
    row = JSON.parse(response.body)["clinical_cases"].find { |c| c["id"] == @case.id }
    assert_equal 0, row["questions_count"]
    assert_not_includes response.body, "Pregunta sintetica"

    reject = ->(q) {
      post "/v2/admin/question_contributions/#{q.id}/reject",
           params: { rejection_reason: "No aplica" }, headers: @admin_headers, as: :json
      assert_response :success
    }
    reject.call(pending)
    # Otra pregunta rechazada directamente sobre el caso.
    other = @case.questions.create!(text: "Rechazada", status: :rejected,
                                    rejection_reason: "No aplica")
    get "/clinical_cases", headers: @player_headers, as: :json
    row = JSON.parse(response.body)["clinical_cases"].find { |c| c["id"] == @case.id }
    assert_equal 0, row["questions_count"]
    assert_equal "rejected", other.reload.status
  end

  test "the 11th contribution in an hour is rate limited with 429" do
    # rate_limit liga cache_store al definir la clase (NullStore en test): se
    # inyecta un MemoryStore temporal solo para esta prueba y se restaura.
    memory_store = ActiveSupport::Cache::MemoryStore.new
    ClinicalCasesController.class_eval do
      alias_method :rate_limiting_with_original_store, :rate_limiting
      define_method(:rate_limiting) { |**kwargs| rate_limiting_with_original_store(**kwargs.merge(store: memory_store)) }
    end

    10.times do
      post "/clinical_cases/#{@case.id}/question_contributions",
           params: contribution_params, headers: @player_headers, as: :json
      assert_response :created
    end

    post "/clinical_cases/#{@case.id}/question_contributions",
         params: contribution_params, headers: @player_headers, as: :json
    assert_response :too_many_requests
  ensure
    ClinicalCasesController.class_eval do
      remove_method :rate_limiting
      alias_method :rate_limiting, :rate_limiting_with_original_store
      remove_method :rate_limiting_with_original_store
    end
  end

  test "cannot contribute to a non-published case or with fewer than two options" do
    unpublished = ClinicalCase.create!(name: "Pendiente", description: "Desc",
                                       category: categories(:one), status: :pending)
    post "/clinical_cases/#{unpublished.id}/question_contributions",
         params: contribution_params, headers: @player_headers, as: :json
    assert_response :not_found

    bad = { question: { text: "Q", answers_attributes: { "0" => { text: "A" } } } }
    assert_no_difference("Question.count") do
      post "/clinical_cases/#{@case.id}/question_contributions",
           params: bad, headers: @player_headers, as: :json
    end
    assert_response :unprocessable_content
  end

  test "admin pending question contributions lists only pending questions with case, specialty, author, and answers" do
    post "/clinical_cases/#{@case.id}/question_contributions",
         params: contribution_params("Pregunta pendiente de jugador"), headers: @player_headers, as: :json
    assert_response :created
    pending_question = Question.order(:id).last

    @case.questions.create!(text: "Pregunta publicada", status: :published, user: @player)
    @case.questions.create!(text: "Pregunta rechazada", status: :rejected,
                            rejection_reason: "Duplicada", user: @player)

    get "/v2/admin/question_contributions/pending", headers: @admin_headers
    assert_response :success

    rows = JSON.parse(response.body)
    assert_equal [ pending_question.id ], rows.map { |row| row["id"] }

    row = rows.first
    assert_equal "Pregunta pendiente de jugador", row["text"]
    assert_equal "pending", row["status"]
    assert_equal @case.id, row["clinical_case_id"]
    assert_equal @case.name, row["clinical_case_name"]
    assert_equal @case.category_id, row["category_id"]
    assert_equal @case.category.name, row["category_name"]
    assert_equal({ "id" => @player.id, "name" => @player.name, "username" => @player.username }, row["author"])
    assert row["created_at"].present?
    assert_equal 4, row["answers"].size
    assert_equal [ "Opcion A", "Opcion B", "Opcion C", "Opcion D" ], row["answers"].map { |a| a["text"] }
    assert row["answers"].all? { |a| a["id"].is_a?(Integer) }
  end

  test "pending question contributions requires admin authentication" do
    get "/v2/admin/question_contributions/pending", headers: @player_headers
    assert_response :forbidden

    get "/v2/admin/question_contributions/pending"
    assert_response :unauthorized
  end
end
