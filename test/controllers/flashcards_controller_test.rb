require "test_helper"

class FlashcardsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :categories

  setup do
    @author = users(:player_one)
    @other_player = users(:player_two)
    @admin = users(:admin)
    @category = categories(:one)
    @flashcard = Flashcard.create!(
      front: "Front 1",
      back: "Back 1",
      category_id: @category.id,
      status: "published",
      user: @author
    )
  end

  test "should get index when authenticated" do
    get "/flashcards", headers: player_auth_headers(@author), as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
    assert_includes json.map { |c| c["id"] }, @flashcard.id
  end

  test "should get index filtered by category_id when authenticated" do
    get "/flashcards", params: { category_id: @category.id }, headers: player_auth_headers(@author)
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
    assert_includes json.map { |c| c["id"] }, @flashcard.id
  end

  test "should get unauthorized on index without token" do
    get "/flashcards", as: :json
    assert_response :unauthorized
  end

  test "should get due when authenticated" do
    UserFlashcard.create!(user: @author, flashcard: @flashcard)

    get "/flashcards/due", headers: player_auth_headers(@author), as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
    assert_includes json.map { |uf| uf["flashcard_id"] }, @flashcard.id
  end

  test "should get show when authenticated" do
    get "/flashcards/#{@flashcard.id}", headers: player_auth_headers(@author), as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal @flashcard.id, json["id"]
    assert_equal "Front 1", json["front"]
  end

  test "should return not_found for show with invalid id" do
    get "/flashcards/999999", headers: player_auth_headers(@author), as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "record_not_found", json["error_code"]
    assert_equal "No se encontró la flashcard solicitada.", json["error"]
  end

  test "should review flashcard when authenticated" do
    post "/flashcards/#{@flashcard.id}/review", params: { quality: 4 }, headers: player_auth_headers(@author), as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert json["id"].present?
  end

  test "waiting_approval flashcard is visible and reviewable only to author and admin before moderation" do
    pending_card = Flashcard.create!(
      front: "Pending Q",
      back: "Pending A",
      category_id: @category.id,
      status: "waiting_approval",
      user: @author
    )
    UserFlashcard.create!(user: @author, flashcard: pending_card)
    UserFlashcard.create!(user: @admin, flashcard: pending_card)

    # Author: allowed on list, detail, due, review
    get "/flashcards", headers: player_auth_headers(@author), as: :json
    assert_response :success
    assert_includes JSON.parse(response.body).map { |c| c["id"] }, pending_card.id

    get "/flashcards/#{pending_card.id}", headers: player_auth_headers(@author), as: :json
    assert_response :success

    get "/flashcards/due", headers: player_auth_headers(@author), as: :json
    assert_response :success
    assert_includes JSON.parse(response.body).map { |uf| uf["flashcard_id"] }, pending_card.id

    post "/flashcards/#{pending_card.id}/review", params: { quality: 4 }, headers: player_auth_headers(@author), as: :json
    assert_response :success

    # Another player: hidden on list/due and 404 on detail/review (no UserFlashcard created)
    get "/flashcards", headers: player_auth_headers(@other_player), as: :json
    assert_response :success
    assert_not_includes JSON.parse(response.body).map { |c| c["id"] }, pending_card.id

    get "/flashcards/#{pending_card.id}", headers: player_auth_headers(@other_player), as: :json
    assert_response :not_found

    assert_no_difference("UserFlashcard.count") do
      post "/flashcards/#{pending_card.id}/review", params: { quality: 4 }, headers: player_auth_headers(@other_player), as: :json
    end
    assert_response :not_found

    # Even if another player already has a UserFlashcard row, /flashcards/due must omit unapproved cards
    UserFlashcard.create!(user: @other_player, flashcard: pending_card)
    get "/flashcards/due", headers: player_auth_headers(@other_player), as: :json
    assert_response :success
    assert_not_includes JSON.parse(response.body).map { |uf| uf["flashcard_id"] }, pending_card.id

    # Admin: allowed on list, detail, due, review
    get "/flashcards", headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    assert_includes JSON.parse(response.body).map { |c| c["id"] }, pending_card.id

    get "/flashcards/#{pending_card.id}", headers: admin_auth_headers(@admin), as: :json
    assert_response :success

    get "/flashcards/due", headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    assert_includes JSON.parse(response.body).map { |uf| uf["flashcard_id"] }, pending_card.id

    post "/flashcards/#{pending_card.id}/review", params: { quality: 5 }, headers: admin_auth_headers(@admin), as: :json
    assert_response :success
  end

  test "approving a pending flashcard makes it accessible to another player across list, detail, due, and review" do
    post "/v2/flashcards",
      params: { front: "Moderation Q", back: "Moderation A", specialty_id: @category.id },
      headers: player_auth_headers(@author),
      as: :json
    assert_response :created
    card = Flashcard.last
    assert_equal "waiting_approval", card.status

    # Before approval: another player is blocked
    get "/flashcards/#{card.id}", headers: player_auth_headers(@other_player), as: :json
    assert_response :not_found

    # Admin approves
    post "/v2/admin/flashcards/#{card.id}/approve", headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    assert_equal "published", card.reload.status

    # After approval: author, another player, and admin can all access list, detail, review, and due
    [
      [ @author, player_auth_headers(@author) ],
      [ @other_player, player_auth_headers(@other_player) ],
      [ @admin, admin_auth_headers(@admin) ]
    ].each do |user, headers|
      get "/flashcards", headers: headers, as: :json
      assert_response :success
      assert_includes JSON.parse(response.body).map { |c| c["id"] }, card.id

      get "/flashcards/#{card.id}", headers: headers, as: :json
      assert_response :success

      UserFlashcard.find_or_create_by!(user: user, flashcard: card).update!(next_review: nil)
      get "/flashcards/due", headers: headers, as: :json
      assert_response :success
      assert_includes JSON.parse(response.body).map { |uf| uf["flashcard_id"] }, card.id

      post "/flashcards/#{card.id}/review", params: { quality: 4 }, headers: headers, as: :json
      assert_response :success
    end
  end

  test "rejected flashcard is hidden from author and another player across list, detail, due, and review while admin retains access" do
    post "/v2/flashcards",
      params: { front: "Rejected Q", back: "Rejected A", specialty_id: @category.id },
      headers: player_auth_headers(@author),
      as: :json
    assert_response :created
    card = Flashcard.last
    UserFlashcard.create!(user: @other_player, flashcard: card)
    UserFlashcard.create!(user: @admin, flashcard: card)

    # Admin rejects
    post "/v2/admin/flashcards/#{card.id}/reject", headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    assert_equal "not_approved", card.reload.status

    # Author and another player are both blocked across all endpoints
    [ player_auth_headers(@author), player_auth_headers(@other_player) ].each do |headers|
      get "/flashcards", headers: headers, as: :json
      assert_response :success
      assert_not_includes JSON.parse(response.body).map { |c| c["id"] }, card.id

      get "/flashcards/#{card.id}", headers: headers, as: :json
      assert_response :not_found

      get "/flashcards/due", headers: headers, as: :json
      assert_response :success
      assert_not_includes JSON.parse(response.body).map { |uf| uf["flashcard_id"] }, card.id

      post "/flashcards/#{card.id}/review", params: { quality: 3 }, headers: headers, as: :json
      assert_response :not_found
    end

    # Admin retains access
    get "/flashcards", headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    assert_includes JSON.parse(response.body).map { |c| c["id"] }, card.id

    get "/flashcards/#{card.id}", headers: admin_auth_headers(@admin), as: :json
    assert_response :success

    get "/flashcards/due", headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    assert_includes JSON.parse(response.body).map { |uf| uf["flashcard_id"] }, card.id

    post "/flashcards/#{card.id}/review", params: { quality: 3 }, headers: admin_auth_headers(@admin), as: :json
    assert_response :success
  end

  test "soft-deleted flashcard is hidden from author and another player while admin retains access" do
    card = Flashcard.create!(
      front: "Soft Deleted Q",
      back: "Soft Deleted A",
      category_id: @category.id,
      status: "published",
      user: @author
    )
    UserFlashcard.create!(user: @author, flashcard: card)
    UserFlashcard.create!(user: @other_player, flashcard: card)

    delete "/v2/admin/flashcards/#{card.id}?soft=true", headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    assert_equal "deleted", card.reload.status

    [ player_auth_headers(@author), player_auth_headers(@other_player) ].each do |headers|
      get "/flashcards", headers: headers, as: :json
      assert_response :success
      assert_not_includes JSON.parse(response.body).map { |c| c["id"] }, card.id

      get "/flashcards/#{card.id}", headers: headers, as: :json
      assert_response :not_found

      get "/flashcards/due", headers: headers, as: :json
      assert_response :success
      assert_not_includes JSON.parse(response.body).map { |uf| uf["flashcard_id"] }, card.id

      post "/flashcards/#{card.id}/review", params: { quality: 4 }, headers: headers, as: :json
      assert_response :not_found
    end

    get "/flashcards/#{card.id}", headers: admin_auth_headers(@admin), as: :json
    assert_response :success
  end
end
