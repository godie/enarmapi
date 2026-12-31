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

  test "should filter due flashcards by category_id while preserving visibility rules" do
    other_category = categories(:two)
    other_card = Flashcard.create!(
      front: "Other Category Q",
      back: "Other Category A",
      category_id: other_category.id,
      status: "published",
      user: @author
    )
    author_pending_in_category = Flashcard.create!(
      front: "Author Pending Q",
      back: "Author Pending A",
      category_id: @category.id,
      status: "waiting_approval",
      user: @author
    )
    other_player_pending_in_category = Flashcard.create!(
      front: "Other Player Pending Q",
      back: "Other Player Pending A",
      category_id: @category.id,
      status: "waiting_approval",
      user: @other_player
    )

    UserFlashcard.create!(user: @author, flashcard: @flashcard)
    UserFlashcard.create!(user: @author, flashcard: other_card)
    UserFlashcard.create!(user: @author, flashcard: author_pending_in_category)
    UserFlashcard.create!(user: @author, flashcard: other_player_pending_in_category)

    # Scoped to @category: includes published and author's own waiting_approval in @category,
    # excludes cards in other_category and another player's waiting_approval card
    get "/flashcards/due", params: { category_id: @category.id }, headers: player_auth_headers(@author)
    assert_response :success
    scoped_ids = JSON.parse(response.body).map { |uf| uf["flashcard_id"] }
    assert_includes scoped_ids, @flashcard.id
    assert_includes scoped_ids, author_pending_in_category.id
    assert_not_includes scoped_ids, other_card.id
    assert_not_includes scoped_ids, other_player_pending_in_category.id

    # Unscoped: still returns due cards across all categories visible to @author
    get "/flashcards/due", headers: player_auth_headers(@author), as: :json
    assert_response :success
    unscoped_ids = JSON.parse(response.body).map { |uf| uf["flashcard_id"] }
    assert_includes unscoped_ids, @flashcard.id
    assert_includes unscoped_ids, other_card.id
    assert_includes unscoped_ids, author_pending_in_category.id
    assert_not_includes unscoped_ids, other_player_pending_in_category.id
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
    post "/v2/admin/flashcards/#{card.id}/reject",
      params: { rejection_reason: "Contenido incompleto" },
      headers: admin_auth_headers(@admin),
      as: :json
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

  test "shared flashcard serialization never exposes rejection_reason" do
    card = Flashcard.create!(
      front: "Q", back: "A", category_id: @category.id, status: "published", user: @author
    )
    # Motivo interno asignado directamente (evitando callbacks): la serializacion
    # compartida nunca debe devolverlo.
    card.update_columns(rejection_reason: "motivo interno")
    get "/flashcards/#{card.id}", headers: player_auth_headers(@author), as: :json
    assert_response :success
    assert_not JSON.parse(response.body).key?("rejection_reason")
  end

  test "rejection_reason is cleared when a rejected flashcard is published" do
    post "/v2/flashcards",
      params: { front: "Q", back: "A", specialty_id: @category.id },
      headers: player_auth_headers(@author), as: :json
    card = Flashcard.last
    post "/v2/admin/flashcards/#{card.id}/reject",
      params: { rejection_reason: "Contenido incompleto" },
      headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    assert_equal "not_approved", card.reload.status
    assert_equal "Contenido incompleto", card.rejection_reason

    put "/v2/admin/flashcards/#{card.id}",
      params: { flashcard: { status: "published" } },
      headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    card.reload
    assert_equal "published", card.status
    assert_nil card.rejection_reason
    assert_nil JSON.parse(response.body)["rejection_reason"]
  end

  test "admin flashcard_json exposes rejection_reason while the card is rejected" do
    post "/v2/flashcards",
      params: { front: "Q", back: "A", specialty_id: @category.id },
      headers: player_auth_headers(@author), as: :json
    card = Flashcard.last
    post "/v2/admin/flashcards/#{card.id}/reject",
      params: { rejection_reason: "Contenido incompleto" },
      headers: admin_auth_headers(@admin), as: :json
    assert_response :success

    put "/v2/admin/flashcards/#{card.id}",
      params: { flashcard: { front: "Frente editado" } },
      headers: admin_auth_headers(@admin), as: :json
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal "Contenido incompleto", body["rejection_reason"]
    card.reload
    assert_equal "not_approved", card.status
    assert_equal "Contenido incompleto", card.rejection_reason
  end
end
