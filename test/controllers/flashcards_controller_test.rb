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

  test "nested due payload never exposes rejection_reason even when set on the card" do
    # Se asigna el motivo directamente (evitando callbacks/validaciones) para
    # simular una tarjeta ya rechazada cuyo motivo persiste en la base de datos.
    @flashcard.update_columns(rejection_reason: "motivo interno de rechazo")
    UserFlashcard.create!(user: @author, flashcard: @flashcard)

    get "/flashcards/due", headers: player_auth_headers(@author), as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
    entry = json.find { |uf| uf["flashcard_id"] == @flashcard.id }
    assert_not_nil entry, "la tarjeta del autor debe aparecer en /flashcards/due"
    nested = entry["flashcard"]
    assert_not_nil nested, "el payload anidado debe incluir la tarjeta"
    assert_not nested.key?("rejection_reason"), "el motivo de rechazo no debe filtrarse en la serializacion anidada"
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

    # Paginated index also includes enrolled and review_status
    get "/flashcards", params: { page: 1, per_page: 10 }, headers: player_auth_headers(@other_player)
    assert_response :success

    paginated_cards = JSON.parse(response.body)["flashcards"]
    paginated_first = paginated_cards.find { |c| c["id"] == @flashcard.id }
    paginated_second = paginated_cards.find { |c| c["id"] == second_card.id }

    assert_equal true, paginated_first["enrolled"]
    assert_equal "reviewing", paginated_first["review_status"]
    assert_equal false, paginated_second["enrolled"]
    assert_nil paginated_second["review_status"]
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
      rejection_reason: "Contenido incompleto",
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
      rejection_reason: "Contenido incompleto",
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

  test "single-card enroll returns existing enrollment and preserves progress on concurrent validation duplicate" do
    future_time = 5.days.from_now.change(usec: 0)
    existing = UserFlashcard.create!(
      user: @other_player,
      flashcard: @flashcard,
      status: "reviewing",
      repetitions: 3,
      interval: 10,
      ease_factor: 2.6,
      next_review: future_time
    )

    # Simulate a concurrent request where the initial lookup misses and create! hits
    # ActiveRecord uniqueness validation (ActiveRecord::RecordInvalid).
    FlashcardsController.any_instance.stubs(:existing_enrollment).returns(nil)

    assert_no_difference("UserFlashcard.count") do
      post "/flashcards/#{@flashcard.id}/enroll", headers: player_auth_headers(@other_player), as: :json
    end
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal true, json["enrolled"]
    assert_equal true, json["already_enrolled"]
    assert_equal @flashcard.id, json["flashcard_id"]
    assert_equal "reviewing", json["review_status"]
    assert_equal existing.id, json.dig("user_flashcard", "id")

    existing.reload
    assert_equal "reviewing", existing.status
    assert_equal 3, existing.repetitions
    assert_equal 10, existing.interval
    assert_in_delta 2.6, existing.ease_factor, 0.001
    assert_equal future_time, existing.next_review
  end

  test "enroll_deck rejects invalid category_id formats with unprocessable_content and no changes" do
    other_category = categories(:two)
    invalid_values = [
      "",
      "   ",
      "abc",
      "0",
      0,
      -1,
      "-1",
      "1.5",
      1.5,
      "#{@category.id},#{other_category.id}",
      [ @category.id ],
      [ @category.id, other_category.id ],
      { id: @category.id },
      true
    ]

    Flashcard.expects(:visible_to).never

    invalid_values.each do |invalid_value|
      assert_no_difference("UserFlashcard.count") do
        post "/flashcards/enroll_deck",
          params: { category_id: invalid_value },
          headers: player_auth_headers(@other_player),
          as: :json
      end
      assert_response :unprocessable_content, "Expected 422 for category_id=#{invalid_value.inspect}"
    end
  end

  test "enroll_deck exceeding per-request limit enrolls remaining cards on second call without resetting progress" do
    card_2 = Flashcard.create!(
      front: "Deck Cap Q2",
      back: "Deck Cap A2",
      category_id: @category.id,
      status: "published",
      user: @author
    )
    card_3 = Flashcard.create!(
      front: "Deck Cap Q3",
      back: "Deck Cap A3",
      category_id: @category.id,
      status: "published",
      user: @author
    )
    card_4 = Flashcard.create!(
      front: "Deck Cap Q4",
      back: "Deck Cap A4",
      category_id: @category.id,
      status: "published",
      user: @author
    )

    pre_existing_next_review = 7.days.from_now.change(usec: 0)
    pre_existing = UserFlashcard.create!(
      user: @other_player,
      flashcard: @flashcard,
      status: "reviewing",
      repetitions: 2,
      interval: 6,
      next_review: pre_existing_next_review
    )

    FlashcardsController.any_instance.stubs(:deck_enroll_max_cards).returns(2)
    FlashcardsController.any_instance.stubs(:deck_enroll_batch_size).returns(1)

    assert_difference("UserFlashcard.count", 2) do
      post "/flashcards/enroll_deck",
        params: { category_id: @category.id.to_s },
        headers: player_auth_headers(@other_player),
        as: :json
    end
    assert_response :success

    first_json = JSON.parse(response.body)
    assert_equal @category.id, first_json["category_id"]
    assert_equal 2, first_json["enrolled_count"]
    assert_equal 4, first_json["total_visible_count"]
    assert_equal 3, first_json["enrolled_total_count"]
    assert_equal 1, first_json["remaining_unenrolled_count"]

    assert UserFlashcard.exists?(user: @other_player, flashcard: card_2, status: "new", next_review: nil)
    assert UserFlashcard.exists?(user: @other_player, flashcard: card_3, status: "new", next_review: nil)
    assert_not UserFlashcard.exists?(user: @other_player, flashcard: card_4)

    # Advance progress on a card enrolled in the first batch before the second call
    card_2_next_review = 3.days.from_now.change(usec: 0)
    card_2_enrollment = UserFlashcard.find_by!(user: @other_player, flashcard: card_2)
    card_2_enrollment.update!(status: "reviewing", repetitions: 1, interval: 3, next_review: card_2_next_review)

    assert_difference("UserFlashcard.count", 1) do
      post "/flashcards/enroll_deck",
        params: { category_id: @category.id },
        headers: player_auth_headers(@other_player),
        as: :json
    end
    assert_response :success

    second_json = JSON.parse(response.body)
    assert_equal @category.id, second_json["category_id"]
    assert_equal 1, second_json["enrolled_count"]
    assert_equal 4, second_json["total_visible_count"]
    assert_equal 4, second_json["enrolled_total_count"]
    assert_equal 0, second_json["remaining_unenrolled_count"]

    assert UserFlashcard.exists?(user: @other_player, flashcard: card_4, status: "new", next_review: nil)

    # Progress on previously enrolled and already-reviewed cards is preserved
    pre_existing.reload
    assert_equal "reviewing", pre_existing.status
    assert_equal 2, pre_existing.repetitions
    assert_equal 6, pre_existing.interval
    assert_equal pre_existing_next_review, pre_existing.next_review

    card_2_enrollment.reload
    assert_equal "reviewing", card_2_enrollment.status
    assert_equal 1, card_2_enrollment.repetitions
    assert_equal 3, card_2_enrollment.interval
    assert_equal card_2_next_review, card_2_enrollment.next_review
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

  test "enroll_deck enforces per-user rate limit and returns 429 with Retry-After" do
    store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = store
    limit = FlashcardsController::DECK_ENROLL_RATE_LIMIT
    # Otro usuario autenticado (aún sin peticiones de inscripción) no debe ser
    # throttled por el límite del primer usuario.
    other_headers = player_auth_headers(@author)

    # `limit` tarjetas publicadas en la categoría para que cada petición inscribe algo.
    limit.times do |i|
      Flashcard.create!(front: "Rate #{i}", back: "A #{i}", category_id: @category.id,
                        status: "published", user: @author)
    end

    begin
      limit.times do |i|
        post "/flashcards/enroll_deck",
          params: { category_id: @category.id },
          headers: player_auth_headers(@other_player),
          as: :json
        assert_response :success, "Request #{i} should succeed before hitting the limit"
      end

      assert_no_difference("UserFlashcard.count") do
        post "/flashcards/enroll_deck",
          params: { category_id: @category.id },
          headers: player_auth_headers(@other_player),
          as: :json
      end
      assert_response :too_many_requests
      assert_equal "60", response.headers["Retry-After"]

      # Otro usuario autenticado no es throttled por el límite del primero
      post "/flashcards/enroll_deck",
        params: { category_id: @category.id },
        headers: other_headers,
        as: :json
      assert_response :success

      # Límite se reajusta tras la ventana: la misma petición que antes era 429
      # ahora vuelve a tener éxito.
      travel 61.seconds do
        post "/flashcards/enroll_deck",
          params: { category_id: @category.id },
          headers: player_auth_headers(@other_player),
          as: :json
        assert_response :success
      end
    ensure
      store.clear
      ApplicationController.rate_limit_store = nil
    end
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
