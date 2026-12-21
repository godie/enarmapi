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

  test "admin can update a flashcard" do
    card = Flashcard.create!(front: "F", back: "B", status: "published", user: @player)

    put "/v2/admin/flashcards/#{card.id}",
        params: { flashcard: { front: "Nuevo frente", status: "not_approved", tags: "a,b" } },
        headers: @admin_headers, as: :json

    assert_response :success
    card.reload
    assert_equal "Nuevo frente", card.front
    assert_equal "not_approved", card.status
    assert_equal "a,b", card.tags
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

  test "pending flashcards lists only waiting_approval for admins" do
    Flashcard.create!(front: "Q?", back: "A", status: "waiting_approval", user: @player)
    Flashcard.create!(front: "Pub", back: "A", status: "published", user: @player)

    get "/v2/admin/flashcards/pending", headers: @admin_headers
    assert_response :success
    fronts = JSON.parse(response.body).map { |c| c["front"] }
    assert_equal [ "Q?" ], fronts

    get "/v2/admin/flashcards/pending", headers: @player_headers
    assert_response :forbidden
  end

  test "approve publishes and reject marks not_approved; re-moderating is 404" do
    card = Flashcard.create!(front: "Q?", back: "A", status: "waiting_approval", user: @player)

    post "/v2/admin/flashcards/#{card.id}/approve", headers: @admin_headers
    assert_response :success
    assert_equal "published", card.reload.status

    post "/v2/admin/flashcards/#{card.id}/reject", headers: @admin_headers
    assert_response :not_found

    other = Flashcard.create!(front: "Q2", back: "A", status: "waiting_approval", user: @player)
    post "/v2/admin/flashcards/#{other.id}/reject", headers: @admin_headers
    assert_response :success
    assert_equal "not_approved", other.reload.status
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

  test "admin approves a pending contribution" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :pending)

    post "/v2/admin/contributions/#{contribution.id}/approve", headers: @admin_headers, as: :json

    assert_response :success
    assert_equal "published", contribution.reload.status
  end

  test "admin rejects a pending contribution with a reason" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :pending)

    post "/v2/admin/contributions/#{contribution.id}/reject",
         params: { rejection_reason: "Contenido duplicado" }, headers: @admin_headers, as: :json

    assert_response :success
    assert_equal "rejected", contribution.reload.status
    assert_equal "Contenido duplicado", contribution.rejection_reason
  end

  test "rejecting without a reason is rejected" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :pending)

    post "/v2/admin/contributions/#{contribution.id}/reject", headers: @admin_headers, as: :json

    assert_response :unprocessable_entity
    assert_equal "pending", contribution.reload.status
  end

  test "an already moderated contribution cannot be moderated again" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :published)

    post "/v2/admin/contributions/#{contribution.id}/approve", headers: @admin_headers, as: :json
    assert_response :not_found
    assert_not_includes response.body, "Contribucion"

    post "/v2/admin/contributions/#{contribution.id}/reject", headers: @admin_headers, as: :json
    assert_response :not_found
  end

  test "players and anonymous users cannot moderate contributions" do
    contribution = ClinicalCase.create!(name: "Contribucion", description: "Descripcion",
                                        category: categories(:one), status: :pending)

    post "/v2/admin/contributions/#{contribution.id}/approve", headers: @player_headers, as: :json
    assert_response :forbidden

    post "/v2/admin/contributions/#{contribution.id}/approve", as: :json
    assert_response :unauthorized

    assert_equal "pending", contribution.reload.status
  end
end
