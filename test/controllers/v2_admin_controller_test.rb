require "test_helper"

class V2AdminControllerTest < ActionDispatch::IntegrationTest
  fixtures :categories

  setup do
    @admin = User.create!(email: "admin-v2@example.com", password: "password123", username: "adminv2", role: :admin)
    @player = User.create!(email: "player-v2@example.com", password: "password123", username: "playerv2")
    @admin_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: @admin.id)}" }
    @player_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: @player.id)}" }
  end

  test "admin stats returns global counters" do
    get "/v2/admin/stats", headers: @admin_headers
    assert_response :success

    json = JSON.parse(response.body)
    assert json.key?("totalUsers")
    assert json.key?("activeUsersToday")
    assert json.key?("newSubscriptions")
    assert_operator json["totalUsers"], :>=, 2
  end

  test "admin stats counts users active today" do
    category = Category.create!(name: "Admin Stats Category")
    question = Question.create!(text: "q", category: category)
    answer = question.answers.create!(text: "a", is_correct: true)

    get "/v2/admin/stats", headers: @admin_headers
    before = JSON.parse(response.body)["activeUsersToday"]

    UserAnswer.create!(user: @player, question: question, answer: answer)

    get "/v2/admin/stats", headers: @admin_headers
    assert_equal before + 1, JSON.parse(response.body)["activeUsersToday"]
  end

  test "clinical cases review summary returns counts by status for admins only" do
    get "/v2/admin/clinical_cases/review_summary", headers: @admin_headers
    assert_response :success
    before = JSON.parse(response.body)
    assert_equal %w[pending published rejected], before.keys.sort

    ClinicalCase.create!(name: "Pendiente", description: "d", category: categories(:one), status: :pending)
    ClinicalCase.create!(name: "Publicado", description: "d", category: categories(:one), status: :published)
    ClinicalCase.create!(name: "Rechazado", description: "d", category: categories(:one),
                         status: :rejected, rejection_reason: "Motivo")

    get "/v2/admin/clinical_cases/review_summary", headers: @admin_headers
    assert_response :success
    after = JSON.parse(response.body)
    assert_equal before["pending"] + 1, after["pending"]
    assert_equal before["published"] + 1, after["published"]
    assert_equal before["rejected"] + 1, after["rejected"]

    get "/v2/admin/clinical_cases/review_summary", headers: @player_headers
    assert_response :forbidden
    get "/v2/admin/clinical_cases/review_summary"
    assert_response :unauthorized
  end

  test "admin can update a flashcard" do
    card = Flashcard.create!(front: "F", back: "B", status: "published", user: @player)

    put "/v2/admin/flashcards/#{card.id}",
        params: { flashcard: { front: "Nuevo frente", status: "not_approved", rejection_reason: "  Contenido obsoleto  ", tags: "a,b" } },
        headers: @admin_headers, as: :json

    assert_response :success
    body = JSON.parse(response.body)
    assert_equal "Contenido obsoleto", body["rejection_reason"]
    card.reload
    assert_equal "Nuevo frente", card.front
    assert_equal "not_approved", card.status
    assert_equal "Contenido obsoleto", card.rejection_reason
    assert_equal "a,b", card.tags
  end

  test "admin update transitioning flashcard to not_approved requires a non-empty text rejection_reason" do
    card = Flashcard.create!(front: "F", back: "B", status: "published", user: @player)

    [
      { front: "Nuevo", status: "not_approved" },
      { front: "Nuevo", status: "not_approved", rejection_reason: "   " },
      { front: "Nuevo", status: "not_approved", rejection_reason: 123 },
      { front: "Nuevo", status: "not_approved", rejection_reason: true },
      { front: "Nuevo", status: "not_approved", rejection_reason: [ "Motivo" ] },
      { front: "Nuevo", status: "not_approved", rejection_reason: { text: "Motivo" } }
    ].each do |payload|
      put "/v2/admin/flashcards/#{card.id}",
          params: { flashcard: payload },
          headers: @admin_headers, as: :json
      assert_response :unprocessable_content
      assert_equal "published", card.reload.status
      assert_nil card.rejection_reason
    end
  end

  test "admin can delete a flashcard" do
    card = Flashcard.create!(front: "F", back: "B", status: "published", user: @player)

    assert_difference("Flashcard.count", -1) do
      delete "/v2/admin/flashcards/#{card.id}", headers: @admin_headers, as: :json
    end
    assert_response :no_content
  end

  test "soft delete marks the flashcard as deleted without removing it" do
    card = Flashcard.create!(front: "F", back: "B", status: "published", user: @player)

    delete "/v2/admin/flashcards/#{card.id}?soft=true", headers: @admin_headers, as: :json

    assert_response :success
    assert_equal "deleted", card.reload.status
  end

  test "admin can moderate and soft-delete legacy flashcards exceeding text max length" do
    legacy_front = "f" * (Flashcard::MAX_TEXT_LENGTH + 100)
    legacy_back = "b" * (Flashcard::MAX_TEXT_LENGTH + 100)
    card = Flashcard.new(
      front: legacy_front,
      back: legacy_back,
      status: "waiting_approval",
      user: @player
    )
    card.save!(validate: false)

    post "/v2/admin/flashcards/#{card.id}/approve", headers: @admin_headers
    assert_response :success
    assert_equal "published", card.reload.status

    delete "/v2/admin/flashcards/#{card.id}?soft=true", headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "deleted", card.reload.status

    put "/v2/admin/flashcards/#{card.id}",
        params: { flashcard: { front: "x" * (Flashcard::MAX_TEXT_LENGTH + 1) } },
        headers: @admin_headers, as: :json
    assert_response :unprocessable_content
    assert_equal legacy_front, card.reload.front
  end

  test "flashcard update requires admin" do
    card = Flashcard.create!(front: "F", back: "B", status: "published", user: @player)

    put "/v2/admin/flashcards/#{card.id}", params: { flashcard: { front: "x" } }, headers: @player_headers, as: :json
    assert_response :forbidden

    delete "/v2/admin/flashcards/#{card.id}", headers: @player_headers, as: :json
    assert_response :forbidden
  end

  test "flashcard update returns 404 for unknown id" do
    put "/v2/admin/flashcards/999999", params: { flashcard: { front: "x" } }, headers: @admin_headers, as: :json
    assert_response :not_found
  end

  test "newSubscriptions counts subscriptions, not users" do
    Subscription.create!(user: @player, plan: "premium_monthly", status: "active")

    get "/v2/admin/stats", headers: @admin_headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 1, json["newSubscriptions"]
    assert_operator json["totalUsers"], :>=, 1
  end

  test "revenueToday sums the plan amount of subscriptions created today" do
    Subscription.create!(user: @player, plan: "premium_monthly", status: "active")

    get "/v2/admin/stats", headers: @admin_headers
    assert_response :success

    expected = StripeService::PLANS["premium_monthly"][:amount_cents] / 100.0
    assert_equal expected, JSON.parse(response.body)["revenueToday"]
  end

  test "stats expose real service status" do
    get "/v2/admin/stats", headers: @admin_headers
    assert_response :success

    services = JSON.parse(response.body)["services"]
    assert_not_nil services
    assert_equal GenerativeAiService.configured?, services["ai"]
    assert_equal StripeService.configured?, services["stripe"]
  end

  test "admin stats rejects non admin users" do
    get "/v2/admin/stats", headers: @player_headers
    assert_response :forbidden
  end

  test "admin stats requires authentication" do
    get "/v2/admin/stats"
    assert_response :unauthorized
  end

  test "pending flashcards lists only waiting_approval for admins with metadata" do
    card = Flashcard.create!(
      front: "Q?",
      back: "A",
      status: "waiting_approval",
      category: categories(:one),
      user: @player,
      tags: "cardio,urgencias"
    )
    Flashcard.create!(front: "Pub", back: "A", status: "published", user: @player)

    get "/v2/admin/flashcards/pending", headers: @admin_headers
    assert_response :success
    rows = JSON.parse(response.body)
    assert_equal [ "Q?" ], rows.map { |c| c["front"] }

    row = rows.first
    assert_equal card.id, row["id"]
    assert_equal "waiting_approval", row["status"]
    assert_equal categories(:one).id, row["category_id"]
    assert_equal categories(:one).name, row["category_name"]
    assert_equal({ "id" => @player.id, "name" => @player.name, "username" => @player.username }, row["author"])
    assert_equal "cardio,urgencias", row["tags"]
    assert row["created_at"].present?

    get "/v2/admin/flashcards/pending", headers: @player_headers
    assert_response :forbidden
  end

  test "approve publishes and reject marks not_approved with reason; re-moderating is 404" do
    card = Flashcard.create!(front: "Q?", back: "A", status: "waiting_approval", user: @player)

    post "/v2/admin/flashcards/#{card.id}/approve", headers: @admin_headers
    assert_response :success
    assert_equal "published", card.reload.status

    post "/v2/admin/flashcards/#{card.id}/reject", headers: @admin_headers
    assert_response :not_found

    other = Flashcard.create!(front: "Q2", back: "A", status: "waiting_approval", user: @player)
    post "/v2/admin/flashcards/#{other.id}/reject",
         params: { rejection_reason: "  Contenido inexacto  " }, headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "not_approved", other.reload.status
    assert_equal "Contenido inexacto", other.rejection_reason
  end

  test "rejecting a flashcard without a non-empty text reason returns 422 without changing status" do
    card = Flashcard.create!(front: "Q3", back: "A", status: "waiting_approval", user: @player)

    [
      {},
      { rejection_reason: "   " },
      { rejection_reason: 123 },
      { rejection_reason: true },
      { rejection_reason: [ "Motivo" ] },
      { rejection_reason: { text: "Motivo" } }
    ].each do |payload|
      post "/v2/admin/flashcards/#{card.id}/reject",
           params: payload, headers: @admin_headers, as: :json
      assert_response :unprocessable_content
      assert_equal "waiting_approval", card.reload.status
      assert_nil card.rejection_reason
    end
  end

  test "previously rejected flashcards with nil rejection_reason remain editable" do
    card = Flashcard.create!(front: "Old Q", back: "Old A", status: "waiting_approval", user: @player)
    card.update_columns(status: "not_approved", rejection_reason: nil)

    put "/v2/admin/flashcards/#{card.id}",
        params: { flashcard: { front: "Edited Q" } }, headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "Edited Q", card.reload.front
    assert_equal "not_approved", card.status
    assert_nil card.rejection_reason

    put "/v2/admin/flashcards/#{card.id}",
        params: { flashcard: { back: "Edited A", status: "not_approved" } }, headers: @admin_headers, as: :json
    assert_response :success
    assert_equal "Edited A", card.reload.back
    assert_equal "not_approved", card.status
    assert_nil card.rejection_reason
  end

  test "players and anonymous users cannot moderate flashcards" do
    card = Flashcard.create!(front: "Q4", back: "A", status: "waiting_approval", user: @player)

    post "/v2/admin/flashcards/#{card.id}/reject",
         params: { rejection_reason: "Motivo" }, headers: @player_headers, as: :json
    assert_response :forbidden

    post "/v2/admin/flashcards/#{card.id}/reject",
         params: { rejection_reason: "Motivo" }, as: :json
    assert_response :unauthorized

    assert_equal "waiting_approval", card.reload.status
    assert_nil card.rejection_reason
  end

  test "pending flashcards returns all waiting_approval cards for queues larger than one page" do
    55.times do |i|
      Flashcard.create!(front: "Pending #{i + 1}", back: "A", status: "waiting_approval", user: @player)
    end

    get "/v2/admin/flashcards/pending", headers: @admin_headers
    assert_response :success

    fronts = JSON.parse(response.body).map { |c| c["front"] }
    assert_equal 55, fronts.size
    assert_equal "Pending 1", fronts.first
    assert_equal "Pending 55", fronts.last
  end

  def publishable_contribution(name: "Contribucion")
    record = ClinicalCase.create!(name: name, description: "Descripcion",
                                  category: categories(:one), status: :pending)
    question = Question.create!(text: "Pregunta", clinical_case: record, needs_review: false)
    question.answers.create!(text: "Opcion correcta", is_correct: true)
    3.times { |i| question.answers.create!(text: "Opcion #{i}", is_correct: false) }
    record
  end

  test "admin approves a pending contribution" do
    contribution = publishable_contribution

    post "/v2/admin/contributions/#{contribution.id}/approve", headers: @admin_headers, as: :json

    assert_response :success
    assert_equal({ "id" => contribution.id, "status" => "published" }, JSON.parse(response.body))
    assert_equal "published", contribution.reload.status
  end

  test "admin rejects a pending contribution with a reason" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :pending)

    post "/v2/admin/contributions/#{contribution.id}/reject",
         params: { rejection_reason: "Contenido duplicado" }, headers: @admin_headers, as: :json

    assert_response :success
    assert_equal({ "id" => contribution.id, "status" => "rejected" }, JSON.parse(response.body))
    assert_equal "rejected", contribution.reload.status
    assert_equal "Contenido duplicado", contribution.rejection_reason
  end

  test "rejecting without a reason is rejected" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :pending)

    post "/v2/admin/contributions/#{contribution.id}/reject", headers: @admin_headers, as: :json

    assert_response :unprocessable_content
    assert_equal({ "errors" => [ "No se pudo completar la moderación" ] }, JSON.parse(response.body))
    assert_equal "pending", contribution.reload.status
  end

  test "an already moderated contribution cannot be moderated again" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :published)

    post "/v2/admin/contributions/#{contribution.id}/approve", headers: @admin_headers, as: :json
    assert_response :not_found
    assert_equal({ "error" => "Contribución no encontrada" }, JSON.parse(response.body))
    assert_not_includes response.body, "Contribucion"

    post "/v2/admin/contributions/#{contribution.id}/reject", headers: @admin_headers, as: :json
    assert_response :not_found
    assert_equal({ "error" => "Contribución no encontrada" }, JSON.parse(response.body))
  end

  test "players and anonymous users cannot moderate contributions" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :pending)

    [ "approve", "reject" ].each do |action|
      post "/v2/admin/contributions/#{contribution.id}/#{action}", headers: @player_headers, as: :json
      assert_response :forbidden, "#{action} con jugador"

      post "/v2/admin/contributions/#{contribution.id}/#{action}", as: :json
      assert_response :unauthorized, "#{action} anonimo"
    end

    assert_equal "pending", contribution.reload.status
  end

  test "a contribution without a confirmed key cannot be published" do
    no_questions = ClinicalCase.create!(name: "Sin preguntas", description: "Descripcion",
                                        category: categories(:one), status: :pending)
    post "/v2/admin/contributions/#{no_questions.id}/approve", headers: @admin_headers, as: :json
    assert_response :unprocessable_content
    assert_equal({ "error" => "La contribución no tiene una clave de respuesta válida", "error_code" => "invalid_key" },
                 JSON.parse(response.body))
    assert_equal "pending", no_questions.reload.status

    pending = ClinicalCase.create!(name: "Pendiente", description: "Descripcion",
                                   category: categories(:one), status: :pending)
    question = Question.create!(text: "Pregunta", clinical_case: pending, needs_review: true)
    question.answers.create!(text: "Opcion", is_correct: true)
    post "/v2/admin/contributions/#{pending.id}/approve", headers: @admin_headers, as: :json
    assert_response :unprocessable_content
    assert_equal({ "error" => "La contribución no tiene una clave de respuesta válida", "error_code" => "invalid_key" },
                 JSON.parse(response.body))
    assert_equal "pending", pending.reload.status

    [ 0, 2 ].each do |correct_count|
      record = ClinicalCase.create!(name: "Claves #{correct_count}", description: "Descripcion",
                                    category: categories(:one), status: :pending)
      q = Question.create!(text: "Pregunta", clinical_case: record, needs_review: false)
      4.times { |i| q.answers.create!(text: "Opcion #{i}", is_correct: i < correct_count) }
      post "/v2/admin/contributions/#{record.id}/approve", headers: @admin_headers, as: :json
      assert_response :unprocessable_content, "con #{correct_count} correctas"
      assert_equal({ "error" => "La contribución no tiene una clave de respuesta válida", "error_code" => "invalid_key" },
                   JSON.parse(response.body))
      assert_equal "pending", record.reload.status
    end
  end

  test "a blank rejection reason is rejected" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :pending)

    post "/v2/admin/contributions/#{contribution.id}/reject",
         params: { rejection_reason: "   " }, headers: @admin_headers, as: :json

    assert_response :unprocessable_content
    assert_equal "pending", contribution.reload.status
  end

  test "double moderation returns 404 on the second request" do
    contribution = publishable_contribution

    post "/v2/admin/contributions/#{contribution.id}/approve", headers: @admin_headers, as: :json
    assert_response :success

    post "/v2/admin/contributions/#{contribution.id}/reject",
         params: { rejection_reason: "Duplicada" }, headers: @admin_headers, as: :json
    assert_response :not_found
    assert_equal "published", contribution.reload.status
  end
end
