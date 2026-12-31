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

  test "index includes enrolled boolean and review_status for current user" do
    second_card = Flashcard.create!(
      front: "Front 2",
      back: "Back 2",
      category_id: @category.id,
      status: "published",
      user: @author
    )
    UserFlashcard.create!(user: @other_player, flashcard: @flashcard, status: "reviewing")

    get "/flashcards", headers: player_auth_headers(@other_player), as: :json
    assert_response :success

    json = JSON.parse(response.body)
    first_entry = json.find { |c| c["id"] == @flashcard.id }
    second_entry = json.find { |c| c["id"] == second_card.id }

    assert_equal true, first_entry["enrolled"]
    assert_equal "reviewing", first_entry["review_status"]
    assert_equal false, second_entry["enrolled"]
    assert_nil second_entry["review_status"]
  end

  test "non-author can idempotently enroll a published flashcard and see it in due" do
    assert_difference("UserFlashcard.count", 1) do
      post "/flashcards/#{@flashcard.id}/enroll", headers: player_auth_headers(@other_player), as: :json
    end
    assert_response :created
    json = JSON.parse(response.body)
    assert_equal true, json["enrolled"]
    assert_equal false, json["already_enrolled"]
    assert_equal "new", json["review_status"]

    uf = UserFlashcard.find_by!(user: @other_player, flashcard: @flashcard)
    assert_equal "new", uf.status
    assert_nil uf.next_review

    # Calling enroll again is idempotent and preserves existing progress
    future_time = 5.days.from_now.change(usec: 0)
    uf.update!(status: "reviewing", repetitions: 2, interval: 5, next_review: future_time)

    assert_no_difference("UserFlashcard.count") do
      post "/flashcards/#{@flashcard.id}/enroll", headers: player_auth_headers(@other_player), as: :json
    end
    assert_response :success
    repeat_json = JSON.parse(response.body)
    assert_equal true, repeat_json["already_enrolled"]
    assert_equal "reviewing", repeat_json["review_status"]
    assert_equal future_time, uf.reload.next_review
  end

  test "single-card enroll enforces visibility and rejects hidden cards" do
    pending_card = Flashcard.create!(
      front: "Pending Q",
      back: "Pending A",
      category_id: @category.id,
      status: "waiting_approval",
      user: @author
    )
    rejected_card = Flashcard.create!(
      front: "Rejected Q",
      back: "Rejected A",
      category_id: @category.id,
      status: "not_approved",
      user: @author
    )
    deleted_card = Flashcard.create!(
      front: "Deleted Q",
      back: "Deleted A",
      category_id: @category.id,
      status: "deleted",
      user: @author
    )

    [ pending_card, rejected_card, deleted_card ].each do |hidden_card|
      assert_no_difference("UserFlashcard.count") do
        post "/flashcards/#{hidden_card.id}/enroll", headers: player_auth_headers(@other_player), as: :json
      end
      assert_response :not_found
    end
  end

  test "enroll_deck enrolls visible specialty cards idempotently and excludes hidden cards" do
    other_category = categories(:two)
    second_published = Flashcard.create!(
      front: "Cardio Q2",
      back: "Cardio A2",
      category_id: @category.id,
      status: "published",
      user: @author
    )
    other_cat_card = Flashcard.create!(
      front: "Other Cat Q",
      back: "Other Cat A",
      category_id: other_category.id,
      status: "published",
      user: @author
    )
    other_user_pending = Flashcard.create!(
      front: "Other Pending Q",
      back: "Other Pending A",
      category_id: @category.id,
      status: "waiting_approval",
      user: @author
    )
    rejected_card = Flashcard.create!(
      front: "Rejected Q",
      back: "Rejected A",
      category_id: @category.id,
      status: "not_approved",
      user: @author
    )
    deleted_card = Flashcard.create!(
      front: "Deleted Q",
      back: "Deleted A",
      category_id: @category.id,
      status: "deleted",
      user: @author
    )

    # Pre-enroll @flashcard so enroll_deck only inserts missing rows
    existing = UserFlashcard.create!(user: @other_player, flashcard: @flashcard, status: "reviewing", interval: 4)

    assert_difference("UserFlashcard.count", 1) do
      post "/flashcards/enroll_deck",
        params: { category_id: @category.id },
        headers: player_auth_headers(@other_player),
        as: :json
    end
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal 1, json["enrolled_count"]
    assert_equal 2, json["total_visible_count"]
    assert_equal 2, json["enrolled_total_count"]
    assert_equal 0, json["remaining_unenrolled_count"]

    assert UserFlashcard.exists?(user: @other_player, flashcard: second_published, status: "new", next_review: nil)
    assert_equal "reviewing", existing.reload.status
    assert_equal 4, existing.interval
    assert_not UserFlashcard.exists?(user: @other_player, flashcard: other_cat_card)
    assert_not UserFlashcard.exists?(user: @other_player, flashcard: other_user_pending)
    assert_not UserFlashcard.exists?(user: @other_player, flashcard: rejected_card)
    assert_not UserFlashcard.exists?(user: @other_player, flashcard: deleted_card)

    # Newly enrolled card appears in GET /flashcards/due with interval_previews
    get "/flashcards/due", params: { category_id: @category.id }, headers: player_auth_headers(@other_player)
    assert_response :success
    due_json = JSON.parse(response.body)
    enrolled_due = due_json.find { |uf| uf["flashcard_id"] == second_published.id }
    assert_not_nil enrolled_due
    assert_equal "En esta sesión", enrolled_due.dig("interval_previews", "1", "label")
    assert_equal "1 día", enrolled_due.dig("interval_previews", "3", "label")
    assert_equal "3 días", enrolled_due.dig("interval_previews", "4", "label")
    assert_equal "6 días", enrolled_due.dig("interval_previews", "5", "label")

    # Second call is idempotent
    assert_no_difference("UserFlashcard.count") do
      post "/flashcards/enroll_deck",
        params: { category_id: @category.id },
        headers: player_auth_headers(@other_player),
        as: :json
    end
    assert_response :success
    assert_equal 0, JSON.parse(response.body)["enrolled_count"]
  end

  test "enroll_deck returns unprocessable_content when category_id is missing" do
    post "/flashcards/enroll_deck", headers: player_auth_headers(@other_player), as: :json
    assert_response :unprocessable_content
  end
end
