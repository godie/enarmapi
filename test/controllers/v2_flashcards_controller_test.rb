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
    assert_response :unprocessable_content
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
    post "/v2/admin/flashcards/#{card.id}/reject",
      params: { rejection_reason: "Contenido incompleto" },
      headers: admin_auth_headers(admin)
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

  test "player manual creation enforces shared pending flashcard cap" do
    Flashcard::MAX_PENDING_PER_USER.times do |i|
      Flashcard.create!(front: "Pending Q#{i}", back: "Pending A#{i}", status: "waiting_approval", user: @user)
    end

    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards",
          params: { front: "Over cap Q", back: "Over cap A", specialty_id: @category.id },
          headers: player_auth_headers(@user)
      end
    end

    assert_response :unprocessable_content
    assert_equal Flashcard.pending_cap_error_message, JSON.parse(response.body)["error"]
  end

  test "admin manual creation is not blocked by pending flashcard cap" do
    admin = users(:admin)
    Flashcard::MAX_PENDING_PER_USER.times do |i|
      Flashcard.create!(front: "Admin Pending Q#{i}", back: "Admin Pending A#{i}", status: "waiting_approval", user: admin)
    end

    assert_difference("Flashcard.count", 1) do
      assert_difference("UserFlashcard.count", 1) do
        post "/v2/flashcards",
          params: { front: "Admin Published Q", back: "Admin Published A", specialty_id: @category.id },
          headers: admin_auth_headers(admin)
      end
    end

    assert_response :created
    assert_equal "published", Flashcard.last.status
  end

  test "manual creation rolls back flashcard if user_flashcard creation fails" do
    UserFlashcard.any_instance.stubs(:save!).raises(ActiveRecord::RecordInvalid.new(UserFlashcard.new))

    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards",
          params: { front: "Atomic Q", back: "Atomic A", specialty_id: @category.id },
          headers: player_auth_headers(@user)
      end
    end

    assert_response :unprocessable_content
  end

  test "v2 review includes server-computed interval_previews for each due card" do
    card = Flashcard.create!(
      front: "Preview Q",
      back: "Preview A",
      category_id: @category.id,
      status: "published",
      user: @user
    )
    UserFlashcard.create!(user: @user, flashcard: card)

    get "/v2/flashcards/review", headers: player_auth_headers(@user)
    assert_response :success

    entry = JSON.parse(response.body)["flashcards"].find { |c| c["id"] == card.id }
    assert_not_nil entry
    assert_equal "En esta sesión", entry.dig("interval_previews", "1", "label")
    assert_equal "1 día", entry.dig("interval_previews", "3", "label")
    assert_equal "3 días", entry.dig("interval_previews", "4", "label")
    assert_equal "6 días", entry.dig("interval_previews", "5", "label")
  end

  test "batch creates multiple flashcards for player with waiting_approval status" do
    assert_difference("Flashcard.count", 2) do
      assert_difference("UserFlashcard.count", 2) do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: "Batch Q1", back: "Batch A1", tags: "cardio" },
              { front: "Batch Q2", back: "Batch A2" }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :created
    body = JSON.parse(response.body)
    assert_equal 2, body.size
    assert_equal [ "Batch Q1", "Batch Q2" ], body.map { |c| c["front"] }
    assert_equal [ "waiting_approval", "waiting_approval" ], body.map { |c| c["status"] }
    assert_equal [ @category.id, @category.id ], body.map { |c| c["category_id"] }

    body.each do |card|
      assert UserFlashcard.exists?(user: @user, flashcard_id: card["id"])
    end
  end

  test "batch admin creation publishes immediately and bypasses pending cap" do
    admin = users(:admin)
    Flashcard::MAX_PENDING_PER_USER.times do |i|
      Flashcard.create!(front: "Admin Pending Q#{i}", back: "Admin Pending A#{i}", status: "waiting_approval", user: admin)
    end

    assert_difference("Flashcard.count", 2) do
      assert_difference("UserFlashcard.count", 2) do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: "Admin Batch Q1", back: "Admin Batch A1" },
              { front: "Admin Batch Q2", back: "Admin Batch A2" }
            ]
          },
          headers: admin_auth_headers(admin),
          as: :json
      end
    end

    assert_response :created
    body = JSON.parse(response.body)
    assert_equal [ "published", "published" ], body.map { |c| c["status"] }
  end

  test "batch player cannot override status to published" do
    assert_difference("Flashcard.count", 1) do
      post "/v2/flashcards/batch",
        params: {
          flashcards: [
            { front: "Sneaky Batch Q", back: "Sneaky Batch A", status: "published", specialty_id: @category.id }
          ]
        },
        headers: player_auth_headers(@user),
        as: :json
    end

    assert_response :created
    assert_equal "waiting_approval", Flashcard.last.status
  end

  test "batch rejects empty or missing flashcards array" do
    assert_no_difference("Flashcard.count") do
      post "/v2/flashcards/batch",
        params: { flashcards: [] },
        headers: player_auth_headers(@user),
        as: :json
    end
    assert_response :unprocessable_content

    assert_no_difference("Flashcard.count") do
      post "/v2/flashcards/batch",
        params: {},
        headers: player_auth_headers(@user),
        as: :json
    end
    assert_response :unprocessable_content
  end

  test "batch rejects payloads exceeding MAX_BATCH_SIZE" do
    oversized = (V2FlashcardsController::MAX_BATCH_SIZE + 1).times.map do |i|
      { front: "Q#{i}", back: "A#{i}" }
    end

    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards/batch",
          params: { specialty_id: @category.id, flashcards: oversized },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :unprocessable_content
  end

  test "batch rejects invalid items atomically without persisting partial records" do
    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: "Valid Q", back: "Valid A" },
              { front: "", back: "Missing front" }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :unprocessable_content
  end

  test "batch enforces 50-card pending cap atomically" do
    (Flashcard::MAX_PENDING_PER_USER - 2).times do |i|
      Flashcard.create!(front: "Pending Q#{i}", back: "Pending A#{i}", status: "waiting_approval", user: @user)
    end

    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: "Cap Q1", back: "Cap A1" },
              { front: "Cap Q2", back: "Cap A2" },
              { front: "Cap Q3", back: "Cap A3" }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal Flashcard.pending_cap_error_message, body["error"]
    assert_equal "pending_flashcard_cap_exceeded", body["error_code"]

    assert_difference("Flashcard.count", 2) do
      assert_difference("UserFlashcard.count", 2) do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: "Fit Q1", back: "Fit A1" },
              { front: "Fit Q2", back: "Fit A2" }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :created
  end

  test "batch rejects non-existent top-level specialty_id without persisting any flashcards" do
    non_existent_id = Category.maximum(:id).to_i + 10_000

    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: non_existent_id,
            flashcards: [
              { front: "Valid Q1", back: "Valid A1" },
              { front: "Valid Q2", back: "Valid A2" }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal V2FlashcardsController::INVALID_CATEGORY_MESSAGE, body["error"]
  end

  test "batch rejects non-existent per-card specialty_id atomically without persisting partial records" do
    non_existent_id = Category.maximum(:id).to_i + 10_000

    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards/batch",
          params: {
            flashcards: [
              { front: "Valid Q1", back: "Valid A1", specialty_id: @category.id },
              { front: "Valid Q2", back: "Valid A2", specialty_id: non_existent_id }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal V2FlashcardsController::INVALID_CATEGORY_MESSAGE, body["error"]
  end

  test "batch rejects malformed specialty_id without persisting any flashcards" do
    [ "invalid", 0, -1, false, "   ", [ @category.id ], { id: @category.id } ].each do |bad_id|
      assert_no_difference("Flashcard.count") do
        assert_no_difference("UserFlashcard.count") do
          post "/v2/flashcards/batch",
            params: {
              specialty_id: bad_id,
              flashcards: [ { front: "Valid Q", back: "Valid A" } ]
            },
            headers: player_auth_headers(@user),
            as: :json
        end
      end

      assert_response :unprocessable_content
      assert_equal V2FlashcardsController::INVALID_CATEGORY_MESSAGE, JSON.parse(response.body)["error"]
    end
  end

  test "batch rejects malformed per-card specialty_id instead of falling back to default category" do
    [ "invalid", 0, -1, false, "   ", [ @category.id ], { id: @category.id } ].each do |bad_id|
      assert_no_difference("Flashcard.count") do
        assert_no_difference("UserFlashcard.count") do
          post "/v2/flashcards/batch",
            params: {
              specialty_id: @category.id,
              flashcards: [
                { front: "Valid Q1", back: "Valid A1" },
                { front: "Valid Q2", back: "Valid A2", specialty_id: bad_id }
              ]
            },
            headers: player_auth_headers(@user),
            as: :json
        end
      end

      assert_response :unprocessable_content
      assert_equal V2FlashcardsController::INVALID_CATEGORY_MESSAGE, JSON.parse(response.body)["error"]
    end
  end

  test "batch returns 422 and rolls back all cards if category disappears during save" do
    ephemeral_category = Category.create!(name: "Ephemeral Category")
    original_create_for_user = Flashcard.method(:create_for_user!)

    Flashcard.stub(:create_for_user!, lambda { |**kwargs|
      ephemeral_category.destroy!
      original_create_for_user.call(**kwargs)
    }) do
      assert_no_difference("Flashcard.count") do
        assert_no_difference("UserFlashcard.count") do
          post "/v2/flashcards/batch",
            params: {
              flashcards: [
                { front: "Valid Q1", back: "Valid A1", specialty_id: @category.id },
                { front: "Valid Q2", back: "Valid A2", specialty_id: ephemeral_category.id }
              ]
            },
            headers: player_auth_headers(@user),
            as: :json
        end
      end
    end

    assert_response :unprocessable_content
    assert_equal V2FlashcardsController::INVALID_CATEGORY_MESSAGE, JSON.parse(response.body)["error"]
  end

  test "batch accepts front, back, and tags at exact maximum lengths" do
    max_front = "f" * Flashcard::MAX_TEXT_LENGTH
    max_back = "b" * Flashcard::MAX_TEXT_LENGTH
    max_tags = "t" * Flashcard::MAX_TAGS_LENGTH

    assert_difference("Flashcard.count", 1) do
      assert_difference("UserFlashcard.count", 1) do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: max_front, back: max_back, tags: max_tags }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :created
    created = Flashcard.last
    assert_equal Flashcard::MAX_TEXT_LENGTH, created.front.length
    assert_equal Flashcard::MAX_TEXT_LENGTH, created.back.length
    assert_equal Flashcard::MAX_TAGS_LENGTH, created.tags.length
  end

  test "batch rejects front exceeding maximum length without persisting any flashcards" do
    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: "Valid Q", back: "Valid A" },
              { front: "f" * (Flashcard::MAX_TEXT_LENGTH + 1), back: "Valid A2" }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert body["errors"].any? { |msg| msg.include?(Flashcard::MAX_TEXT_LENGTH.to_s) }
  end

  test "batch rejects back exceeding maximum length without persisting any flashcards" do
    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: "Valid Q", back: "Valid A" },
              { front: "Valid Q2", back: "b" * (Flashcard::MAX_TEXT_LENGTH + 1) }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert body["errors"].any? { |msg| msg.include?(Flashcard::MAX_TEXT_LENGTH.to_s) }
  end

  test "batch rejects tags exceeding maximum length without persisting any flashcards" do
    assert_no_difference("Flashcard.count") do
      assert_no_difference("UserFlashcard.count") do
        post "/v2/flashcards/batch",
          params: {
            specialty_id: @category.id,
            flashcards: [
              { front: "Valid Q", back: "Valid A", tags: "cardio" },
              { front: "Valid Q2", back: "Valid A2", tags: "t" * (Flashcard::MAX_TAGS_LENGTH + 1) }
            ]
          },
          headers: player_auth_headers(@user),
          as: :json
      end
    end

    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert body["errors"].any? { |msg| msg.include?(Flashcard::MAX_TAGS_LENGTH.to_s) }
  end

  test "batch requires authentication" do
    post "/v2/flashcards/batch",
      params: { flashcards: [ { front: "Q", back: "A" } ] },
      as: :json

    assert_response :unauthorized
  end
end

class V2FlashcardsControllerConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    V2AiController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new
    @user = User.create!(
      email: "flashcards-concurrent-#{SecureRandom.hex(6)}@example.com",
      password: "password123",
      username: "fcconc_#{SecureRandom.hex(4)}"
    )
    @headers = player_auth_headers(@user)
  end

  teardown do
    V2AiController.rate_limit_store = nil
    if @user&.persisted?
      AiJob.where(user_id: @user.id).delete_all
      UserFlashcard.where(user_id: @user.id).delete_all
      Flashcard.where(user_id: @user.id).delete_all
      @user.destroy
    end
  end

  test "concurrent manual and AI creation coordinate pending flashcard cap atomically" do
    existing_count = Flashcard::MAX_PENDING_PER_USER - 2
    existing_count.times do |i|
      Flashcard.create!(front: "Seed Q#{i}", back: "Seed A#{i}", status: "waiting_approval", user: @user)
    end

    ai_job = AiJob.create!(user: @user, kind: "generate_flashcards", status: "queued")

    mutex = Mutex.new
    cv = ConditionVariable.new
    arrived = 0
    total_threads = 3
    results = []

    wait_at_barrier = lambda do
      mutex.synchronize do
        arrived += 1
        if arrived == total_threads
          cv.broadcast
        else
          cv.wait(mutex, 5)
        end
      end
    end

    stub_generate = lambda do |_topic, _count, _difficulty|
      wait_at_barrier.call
      # REPEATABLE-READ fijaria el contador antes de esperar el FOR UPDATE.
      ActiveRecord::Base.connection.execute("SET TRANSACTION ISOLATION LEVEL READ COMMITTED")
      [
        { "front" => "Concurrent AI Q1", "back" => "Concurrent AI A1" },
        { "front" => "Concurrent AI Q2", "back" => "Concurrent AI A2" }
      ]
    end

    GenerativeAiService.stub(:generate_flashcards, stub_generate) do
      ai_thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          AiGenerateFlashcardsJob.perform_now(ai_job.id)
        end
        mutex.synchronize { results << [ :ai, ai_job.reload.status ] }
      end

      manual_threads = 2.times.map do |idx|
        Thread.new do
          session = ActionDispatch::Integration::Session.new(Rails.application)
          wait_at_barrier.call
          session.post "/v2/flashcards",
            params: { front: "Concurrent Manual Q#{idx}", back: "Concurrent Manual A#{idx}" },
            headers: @headers
          mutex.synchronize { results << [ :manual, session.response.status ] }
        end
      end

      ([ ai_thread ] + manual_threads).each(&:join)
    end

    final_pending = Flashcard.where(user: @user, status: "waiting_approval").count
    assert_equal Flashcard::MAX_PENDING_PER_USER, final_pending
    assert_equal 2, UserFlashcard.where(user: @user).count

    ai_status = results.find { |kind, _| kind == :ai }.last
    manual_statuses = results.select { |kind, _| kind == :manual }.map(&:last)

    if ai_status == "failed"
      assert_equal 422, ai_job.reload.error_status
      assert_equal [ 201, 201 ], manual_statuses
    else
      assert_equal [ 201, 422 ], manual_statuses.sort
    end
  end
end
