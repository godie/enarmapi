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
      assert_response :unprocessable_entity
      assert_equal "pending", question.reload.status
      assert_empty question.answers.where(is_correct: true)
    end

    post "/v2/admin/question_contributions/#{question.id}/reject",
         params: { rejection_reason: "   " }, headers: @admin_headers, as: :json
    assert_response :unprocessable_entity

    post "/v2/admin/question_contributions/#{question.id}/reject",
         params: { rejection_reason: "Contenido duplicado" }, headers: @admin_headers, as: :json
    assert_response :success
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
    assert_equal "published", question.reload.status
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
    assert_response :unprocessable_entity
  end
end
