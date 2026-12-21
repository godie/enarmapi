require "test_helper"

class V2FlashcardsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :categories
  setup do
    @user = users(:player_one)
    @category = categories(:one)
  end

  test "should create flashcard" do
    assert_difference("Flashcard.count", 1) do
      assert_difference("UserFlashcard.count", 1) do
        post "/v2/flashcards",
          params: { front: "Front text", back: "Back text", specialtyId: @category.id, tags: "tag1, tag2" },
          headers: player_auth_headers(@user)
      end
    end
    assert_response :created

    flashcard = Flashcard.last
    assert_equal "Front text", flashcard.front
    assert_equal "waiting_approval", flashcard.status
    assert_equal "tag1, tag2", flashcard.tags
    assert_equal @category.id, flashcard.category_id
    assert_equal @user.id, flashcard.user_id
    assert UserFlashcard.exists?(user: @user, flashcard: flashcard)
  end

  test "admin creating flashcard publishes it immediately" do
    admin = users(:admin)

    assert_difference("Flashcard.count", 1) do
      assert_difference("UserFlashcard.count", 1) do
        post "/v2/flashcards",
          params: { front: "Admin front", back: "Admin back", specialtyId: @category.id },
          headers: admin_auth_headers(admin)
      end
    end
    assert_response :created

    flashcard = Flashcard.last
    assert_equal "published", flashcard.status
    assert_equal admin.id, flashcard.user_id
    assert UserFlashcard.exists?(user: admin, flashcard: flashcard)
  end

  test "player cannot override status to published via params" do
    assert_difference("Flashcard.count", 1) do
      post "/v2/flashcards",
        params: { front: "Sneaky front", back: "Sneaky back", status: "published" },
        headers: player_auth_headers(@user)
    end
    assert_response :created

    assert_equal "waiting_approval", Flashcard.last.status
  end

  test "player-created flashcard appears in admin pending queue and publishes on approval" do
    admin = users(:admin)

    post "/v2/flashcards",
      params: { front: "Pending player card", back: "Answer", specialty_id: @category.id },
      headers: player_auth_headers(@user)
    assert_response :created

    flashcard = Flashcard.last
    assert_equal "waiting_approval", flashcard.status

    get "/v2/admin/flashcards/pending", headers: admin_auth_headers(admin)
    assert_response :success
    pending_ids = JSON.parse(response.body).map { |c| c["id"] }
    assert_includes pending_ids, flashcard.id

    post "/v2/admin/flashcards/#{flashcard.id}/approve", headers: admin_auth_headers(admin)
    assert_response :success
    assert_equal "published", flashcard.reload.status
  end

  test "should fail to create flashcard with invalid params" do
    post "/v2/flashcards",
      params: { front: "" },
      headers: player_auth_headers(@user)
    assert_response :unprocessable_entity
  end

  test "maps specialty_id (what the frontend sends) to category_id" do
    assert_difference("Flashcard.count", 1) do
      post "/v2/flashcards",
        params: { front: "Front", back: "Back", specialty_id: @category.id },
        headers: player_auth_headers(@user)
    end
    assert_response :created

    assert_equal @category.id, Flashcard.last.category_id
  end

  test "v2 review and answer enforce moderation policy for author, another player, and admin before and after approval" do
    other_player = users(:player_two)
    admin = users(:admin)

    post "/v2/flashcards",
      params: { front: "V2 Pending Q", back: "V2 Pending A", specialty_id: @category.id },
      headers: player_auth_headers(@user)
    assert_response :created
    card = Flashcard.last
    assert_equal "waiting_approval", card.status

    UserFlashcard.create!(user: other_player, flashcard: card)
    UserFlashcard.create!(user: admin, flashcard: card)

    # Before approval:
    # Author can review and answer their own waiting_approval card
    get "/v2/flashcards/review", headers: player_auth_headers(@user)
    assert_response :success
    assert_includes JSON.parse(response.body)["flashcards"].map { |c| c["id"] }, card.id

    post "/v2/flashcards/review/#{card.id}/answer", params: { quality: 4 }, headers: player_auth_headers(@user)
    assert_response :success

    # Another player cannot review or answer another user's waiting_approval card
    get "/v2/flashcards/review", headers: player_auth_headers(other_player)
    assert_response :success
    assert_not_includes JSON.parse(response.body)["flashcards"].map { |c| c["id"] }, card.id

    post "/v2/flashcards/review/#{card.id}/answer", params: { quality: 4 }, headers: player_auth_headers(other_player)
    assert_response :not_found

    # Admin can review and answer
    get "/v2/flashcards/review", headers: admin_auth_headers(admin)
    assert_response :success
    assert_includes JSON.parse(response.body)["flashcards"].map { |c| c["id"] }, card.id

    post "/v2/flashcards/review/#{card.id}/answer", params: { quality: 5 }, headers: admin_auth_headers(admin)
    assert_response :success

    # Admin approves card
    post "/v2/admin/flashcards/#{card.id}/approve", headers: admin_auth_headers(admin)
    assert_response :success
    assert_equal "published", card.reload.status

    # After approval: author, another player, and admin can all review and answer
    UserFlashcard.where(flashcard: card).update_all(next_review: nil)

    [
      player_auth_headers(@user),
      player_auth_headers(other_player),
      admin_auth_headers(admin)
    ].each do |headers|
      get "/v2/flashcards/review", headers: headers
      assert_response :success
      assert_includes JSON.parse(response.body)["flashcards"].map { |c| c["id"] }, card.id

      post "/v2/flashcards/review/#{card.id}/answer", params: { quality: 4 }, headers: headers
      assert_response :success
    end
  end

  test "v2 review and answer block rejected and soft-deleted flashcards for author and another player while admin retains access" do
    other_player = users(:player_two)
    admin = users(:admin)

    post "/v2/flashcards",
      params: { front: "V2 Reject Q", back: "V2 Reject A", specialty_id: @category.id },
      headers: player_auth_headers(@user)
    assert_response :created
    card = Flashcard.last

    UserFlashcard.create!(user: other_player, flashcard: card)
    UserFlashcard.create!(user: admin, flashcard: card)

    # Admin rejects card
    post "/v2/admin/flashcards/#{card.id}/reject", headers: admin_auth_headers(admin)
    assert_response :success
    assert_equal "not_approved", card.reload.status

    [ player_auth_headers(@user), player_auth_headers(other_player) ].each do |headers|
      get "/v2/flashcards/review", headers: headers
      assert_response :success
      assert_not_includes JSON.parse(response.body)["flashcards"].map { |c| c["id"] }, card.id

      post "/v2/flashcards/review/#{card.id}/answer", params: { quality: 3 }, headers: headers
      assert_response :not_found
    end

    get "/v2/flashcards/review", headers: admin_auth_headers(admin)
    assert_response :success
    assert_includes JSON.parse(response.body)["flashcards"].map { |c| c["id"] }, card.id

    post "/v2/flashcards/review/#{card.id}/answer", params: { quality: 3 }, headers: admin_auth_headers(admin)
    assert_response :success

    # Soft-deleted card is also blocked for author and another player
    delete "/v2/admin/flashcards/#{card.id}?soft=true", headers: admin_auth_headers(admin)
    assert_response :success
    assert_equal "deleted", card.reload.status
    UserFlashcard.where(flashcard: card).update_all(next_review: nil)

    [ player_auth_headers(@user), player_auth_headers(other_player) ].each do |headers|
      get "/v2/flashcards/review", headers: headers
      assert_response :success
      assert_not_includes JSON.parse(response.body)["flashcards"].map { |c| c["id"] }, card.id

      post "/v2/flashcards/review/#{card.id}/answer", params: { quality: 3 }, headers: headers
      assert_response :not_found
    end

    get "/v2/flashcards/review", headers: admin_auth_headers(admin)
    assert_response :success
    assert_includes JSON.parse(response.body)["flashcards"].map { |c| c["id"] }, card.id
  end
end
