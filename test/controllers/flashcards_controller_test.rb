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

  test "due_summary returns unauthorized without token" do
    get "/flashcards/due_summary", as: :json
    assert_response :unauthorized
  end

  test "due_summary returns exact total_due and by_category respecting user scope, visible_to, and due predicate without card bodies" do
    other_category = categories(:two)
    other_cat_card = Flashcard.create!(
      front: "Cat 2 Q",
      back: "Cat 2 A",
      category_id: other_category.id,
      status: "published",
      user: @author
    )
    uncategorized_card = Flashcard.create!(
      front: "Uncat Q",
      back: "Uncat A",
      category_id: nil,
      status: "published",
      user: @author
    )
    author_pending_card = Flashcard.create!(
      front: "Author Pending Q",
      back: "Author Pending A",
      category_id: @category.id,
      status: "waiting_approval",
      user: @author
    )
    other_player_pending_card = Flashcard.create!(
      front: "Hidden Pending Q",
      back: "Hidden Pending A",
      category_id: @category.id,
      status: "waiting_approval",
      user: @other_player
    )
    other_user_due_card = Flashcard.create!(
      front: "Other User Due Q",
      back: "Other User Due A",
      category_id: other_category.id,
      status: "published",
      user: @other_player
    )
    future_card = Flashcard.create!(
      front: "Future Q",
      back: "Future A",
      category_id: other_category.id,
      status: "published",
      user: @author
    )

    UserFlashcard.create!(user: @author, flashcard: @flashcard, next_review: nil)
    UserFlashcard.create!(user: @author, flashcard: author_pending_card, next_review: 1.hour.ago)
    UserFlashcard.create!(user: @author, flashcard: other_cat_card, next_review: 10.minutes.ago)
    UserFlashcard.create!(user: @author, flashcard: uncategorized_card, next_review: nil)
    UserFlashcard.create!(user: @author, flashcard: other_player_pending_card, next_review: nil)
    UserFlashcard.create!(user: @author, flashcard: future_card, next_review: 2.days.from_now)
    UserFlashcard.create!(user: @other_player, flashcard: other_user_due_card, next_review: nil)

    get "/flashcards/due_summary", headers: player_auth_headers(@author)
    assert_response :success
    json = JSON.parse(response.body)

    assert_equal [ "by_category", "total_due" ], json.keys.sort
    assert_equal 4, json["total_due"]
    assert_equal(
      { @category.id.to_s => 2, other_category.id.to_s => 1 },
      json["by_category"]
    )
    assert_not_includes response.body, "Cat 2 Q"
    assert_not_includes response.body, "Front 1"
  end

  test "index returns paginated metadata, uncategorized_count, and filters when page is present" do
    other_category = categories(:two)
    card_cat2 = Flashcard.create!(
      front: "Pediatria epiglotitis",
      back: "Haemophilus influenzae",
      category_id: other_category.id,
      status: "published",
      user: @author
    )
    uncat_card = Flashcard.create!(
      front: "General cetoacidosis",
      back: "pH menor a 7.30",
      category_id: nil,
      status: "published",
      user: @author
    )
    author_waiting = Flashcard.create!(
      front: "Autor en revision",
      back: "Respuesta en revision",
      category_id: @category.id,
      status: "waiting_approval",
      user: @author
    )
    other_waiting = Flashcard.create!(
      front: "Otro jugador pendiente",
      back: "No visible",
      category_id: @category.id,
      status: "waiting_approval",
      user: @other_player
    )

    # Paginated with category_ids[] + include_uncategorized
    get "/flashcards",
      params: { page: 1, per_page: 2, category_ids: [ @category.id, other_category.id ], include_uncategorized: true },
      headers: player_auth_headers(@author)
    assert_response :success
    page1 = JSON.parse(response.body)
    assert_equal 1, page1["current_page"]
    assert_equal 2, page1["per_page"]
    assert_equal 4, page1["total_entries"]
    assert_equal 1, page1["uncategorized_count"]
    assert_equal 2, page1["flashcards"].length

    get "/flashcards",
      params: { page: 2, per_page: 2, category_ids: "#{@category.id},#{other_category.id}", include_uncategorized: true },
      headers: player_auth_headers(@author)
    assert_response :success
    page2 = JSON.parse(response.body)
    assert_equal 2, page2["current_page"]
    assert_equal 4, page2["total_entries"]
    all_ids = (page1["flashcards"] + page2["flashcards"]).map { |c| c["id"] }
    assert_equal [ @flashcard.id, card_cat2.id, uncat_card.id, author_waiting.id ].sort, all_ids.sort
    assert_not_includes all_ids, other_waiting.id

    # uncategorized_only
    get "/flashcards",
      params: { page: 1, per_page: 10, uncategorized_only: true },
      headers: player_auth_headers(@author)
    assert_response :success
    uncat_json = JSON.parse(response.body)
    assert_equal [ uncat_card.id ], uncat_json["flashcards"].map { |c| c["id"] }
    assert_equal 1, uncat_json["total_entries"]
    assert_equal 1, uncat_json["uncategorized_count"]

    # status + q filter (admin sees waiting_approval cards from any author)
    get "/flashcards",
      params: { page: 1, per_page: 10, status: "waiting_approval", q: "otro jugador" },
      headers: admin_auth_headers(@admin)
    assert_response :success
    admin_json = JSON.parse(response.body)
    assert_equal [ other_waiting.id ], admin_json["flashcards"].map { |c| c["id"] }
    assert_equal 1, admin_json["total_entries"]

    # Non-admin requesting another player's waiting_approval via q/status still respects visible_to
    get "/flashcards",
      params: { page: 1, per_page: 10, status: "waiting_approval", q: "otro jugador" },
      headers: player_auth_headers(@author)
    assert_response :success
    player_json = JSON.parse(response.body)
    assert_equal [], player_json["flashcards"]
    assert_equal 0, player_json["total_entries"]

    # Search matches back text as well as front text
    get "/flashcards",
      params: { page: 1, per_page: 10, q: "haemophilus" },
      headers: player_auth_headers(@author)
    assert_response :success
    q_json = JSON.parse(response.body)
    assert_equal [ card_cat2.id ], q_json["flashcards"].map { |c| c["id"] }
  end

  test "due endpoint still returns full user_flashcard records with nested flashcard bodies" do
    UserFlashcard.create!(user: @author, flashcard: @flashcard, next_review: nil)

    get "/flashcards/due", params: { category_id: @category.id }, headers: player_auth_headers(@author)
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
    entry = json.find { |uf| uf["flashcard_id"] == @flashcard.id }
    assert_not_nil entry
    assert_equal "Front 1", entry.dig("flashcard", "front")
    assert_equal "Back 1", entry.dig("flashcard", "back")
  end
end
