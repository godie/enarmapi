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
end
