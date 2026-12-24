require "test_helper"

class V2AiControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :categories
  setup do
    @admin = users(:admin)
    @user = users(:player_one)
    @other_user = users(:player_two)
    @category = categories(:one)
    V2AiController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new
    @prev_key = ENV["GOOGLE_API_KEY"]
    ENV["GOOGLE_API_KEY"] = "synthetic-test-key"
  end

  teardown do
    V2AiController.rate_limit_store = nil
    @prev_key.nil? ? ENV.delete("GOOGLE_API_KEY") : ENV["GOOGLE_API_KEY"] = @prev_key
  end

  test "saves generated flashcards as waiting_approval by default" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "AI Front 1", "back" => "AI Back 1" },
      { "front" => "AI Front 2", "back" => "AI Back 2" }
    ])

    assert_difference("Flashcard.count", 2) do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 2, difficulty: "fácil" },
        headers: player_auth_headers(@user)
    end
    assert_response :success

    data = json_response
    assert_equal 2, data.size
    assert_equal "waiting_approval", data.first["status"]
    assert_equal "AI Front 1", data.first["front"]
  end

  test "links the generated flashcards to the current user" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "AI Front 1", "back" => "AI Back 1" }
    ])

    assert_difference("UserFlashcard.count", 1) do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1 },
        headers: player_auth_headers(@user)
    end

    assert_response :success
    assert_equal @user.id, UserFlashcard.order(:id).last.user_id
  end

  test "saves category_id when specialty_id is provided and exposes card in flashcards and due endpoints" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "Cardio Q1", "back" => "Cardio A1" },
      { "front" => "Cardio Q2", "back" => "Cardio A2" }
    ])

    assert_difference("Flashcard.count", 2) do
      post "/v2/ai/generate-flashcards",
        params: { topic: "IAMCEST", count: 2, specialty_id: @category.id },
        headers: player_auth_headers(@user)
    end

    assert_response :success
    data = json_response
    assert_equal 2, data.size
    assert_equal [ @category.id, @category.id ], data.map { |card| card["category_id"] }
    assert_equal [ "waiting_approval", "waiting_approval" ], data.map { |card| card["status"] }

    created_ids = data.map { |card| card["id"] }

    get "/flashcards", params: { category_id: @category.id }, headers: player_auth_headers(@user)
    assert_response :success
    listed_ids = json_response.map { |card| card["id"] }
    created_ids.each { |id| assert_includes listed_ids, id }

    get "/flashcards/due", headers: player_auth_headers(@user)
    assert_response :success
    due_flashcard_ids = json_response.map { |uf| uf["flashcard_id"] }
    created_ids.each { |id| assert_includes due_flashcard_ids, id }
  end

  test "saves category_id when camelCase specialtyId is provided" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "CamelCase Q", "back" => "CamelCase A" }
    ])

    assert_difference("Flashcard.count", 1) do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Arritmias", count: 1, specialtyId: @category.id },
        headers: player_auth_headers(@user)
    end

    assert_response :success
    assert_equal @category.id, json_response.first["category_id"]
    assert_equal @category.id, Flashcard.order(:id).last.category_id
  end

  test "rejects invalid or nonexistent specialty_id without calling AI service" do
    GenerativeAiService.expects(:generate_flashcards).never

    [ 999_999, "abc", 0, -5 ].each do |invalid_id|
      assert_no_difference("Flashcard.count") do
        post "/v2/ai/generate-flashcards",
          params: { topic: "Diabetes", count: 1, specialty_id: invalid_id },
          headers: player_auth_headers(@user)
      end

      assert_response :unprocessable_content
      assert json_response["error"].present?
    end
  end

  test "returns suggestions without persisting when save=false" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "AI Front 1", "back" => "AI Back 1" }
    ])

    assert_no_difference("Flashcard.count") do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, save: false },
        headers: player_auth_headers(@user)
    end
    assert_response :success

    data = json_response
    assert_equal 1, data.size
    assert_equal "AI Front 1", data.first["front"]
    assert_nil data.first["id"]
  end

  test "requires a topic" do
    post "/v2/ai/generate-flashcards",
      params: { topic: "  " },
      headers: player_auth_headers(@user)

    assert_response :bad_request
    assert_equal "El tema es obligatorio", json_response["error"]
  end

  test "requires authentication" do
    post "/v2/ai/generate-flashcards", params: { topic: "Diabetes" }

    assert_response :unauthorized
  end

  test "rejects oversized topic without calling AI service" do
    GenerativeAiService.expects(:generate_flashcards).never

    post "/v2/ai/generate-flashcards",
      params: { topic: "a" * (V2AiController::MAX_TOPIC_LENGTH + 1), count: 1 },
      headers: player_auth_headers(@user)

    assert_response :unprocessable_content
    assert_includes json_response["error"], V2AiController::MAX_TOPIC_LENGTH.to_s
  end

  test "rejects invalid difficulty without calling AI service" do
    GenerativeAiService.expects(:generate_flashcards).never

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, difficulty: "extremo" },
      headers: player_auth_headers(@user)

    assert_response :unprocessable_content
    assert json_response["error"].present?
  end

  test "normalizes unaccented and mixed-case difficulty values" do
    GenerativeAiService.expects(:generate_flashcards)
      .with("Diabetes", 1, "fácil")
      .returns([ { "front" => "Q1", "back" => "A1" } ])

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, difficulty: "Facil", save: false },
      headers: player_auth_headers(@user)

    assert_response :success

    GenerativeAiService.expects(:generate_flashcards)
      .with("Diabetes", 1, "difícil")
      .returns([ { "front" => "Q2", "back" => "A2" } ])

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, difficulty: "DIFICIL", save: false },
      headers: player_auth_headers(@user)

    assert_response :success
  end

  test "rejects persisting when user reaches pending flashcard cap" do
    V2AiController::MAX_PENDING_FLASHCARDS_PER_USER.times do |i|
      Flashcard.create!(front: "Q#{i}", back: "A#{i}", status: "waiting_approval", user: @user)
    end

    GenerativeAiService.expects(:generate_flashcards).never

    assert_no_difference("Flashcard.count") do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1 },
        headers: player_auth_headers(@user)
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], V2AiController::MAX_PENDING_FLASHCARDS_PER_USER.to_s
  end

  test "allows save=false drafts even when user reaches pending flashcard cap" do
    V2AiController::MAX_PENDING_FLASHCARDS_PER_USER.times do |i|
      Flashcard.create!(front: "Q#{i}", back: "A#{i}", status: "waiting_approval", user: @user)
    end

    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "Draft Q", "back" => "Draft A" }
    ])

    assert_no_difference("Flashcard.count") do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, save: false },
        headers: player_auth_headers(@user)
    end

    assert_response :success
    assert_equal "Draft Q", json_response.first["front"]
  end

  test "rate limits repeated requests per user with HTTP 429" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "Q", "back" => "A" }
    ])

    V2AiController::RATE_LIMIT_REQUESTS.times do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, save: false },
        headers: player_auth_headers(@user)
      assert_response :success
    end

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, save: false },
      headers: player_auth_headers(@user)

    assert_response :too_many_requests
    assert json_response["error"].present?

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, save: false },
      headers: player_auth_headers(@other_user)

    assert_response :success
  end

  test "rate limit resets after window expires" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "Q", "back" => "A" }
    ])

    V2AiController::RATE_LIMIT_REQUESTS.times do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, save: false },
        headers: player_auth_headers(@user)
      assert_response :success
    end

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, save: false },
      headers: player_auth_headers(@user)
    assert_response :too_many_requests

    travel(V2AiController::RATE_LIMIT_WINDOW + 1.second) do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, save: false },
        headers: player_auth_headers(@user)
      assert_response :success
    end
  end

  test "bounds AI results to requested count when AI returns more items" do
    oversized_results = Array.new(10) { |i| { "front" => "Q#{i + 1}", "back" => "A#{i + 1}" } }
    GenerativeAiService.stubs(:generate_flashcards).returns(oversized_results)

    assert_difference("Flashcard.count", 2) do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 2 },
        headers: player_auth_headers(@user)
    end

    assert_response :success
    assert_equal 2, json_response.size
    assert_equal [ "Q1", "Q2" ], json_response.map { |c| c["front"] }
  end

  test "rejects AI results with oversized flashcard text without persisting" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "x" * (V2AiController::MAX_FLASHCARD_TEXT_LENGTH + 1), "back" => "Valid back" }
    ])

    assert_no_difference("Flashcard.count") do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1 },
        headers: player_auth_headers(@user)
    end

    assert_response :unprocessable_content
    assert json_response["error"].present?
  end

  test "rejects malformed AI results without persisting" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "Valid front", "back" => "   " }
    ])

    assert_no_difference("Flashcard.count") do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1 },
        headers: player_auth_headers(@user)
    end

    assert_response :unprocessable_content
    assert json_response["error"].present?
  end
end

class V2AiControllerConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    V2AiController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new
    @user = User.create!(
      email: "ai-concurrent-#{SecureRandom.hex(6)}@example.com",
      password: "password123",
      username: "aiconc_#{SecureRandom.hex(4)}"
    )
    @headers = player_auth_headers(@user)
  end

  teardown do
    V2AiController.rate_limit_store = nil
    if @user&.persisted?
      UserFlashcard.where(user_id: @user.id).delete_all
      Flashcard.where(user_id: @user.id).delete_all
      @user.destroy
    end
  end

  test "concurrent requests enforce rate limit atomically with MemoryStore" do
    thread_count = 4
    requests_per_thread = 4
    mutex = Mutex.new
    cv = ConditionVariable.new
    ready = 0
    statuses = []

    GenerativeAiService.stub(:generate_flashcards, ->(*_args) { [ { "front" => "Q", "back" => "A" } ] }) do
      threads = thread_count.times.map do
        Thread.new do
          session = ActionDispatch::Integration::Session.new(Rails.application)

          mutex.synchronize do
            ready += 1
            if ready == thread_count
              cv.broadcast
            else
              cv.wait(mutex, 5)
            end
          end

          local_statuses = requests_per_thread.times.map do
            session.post "/v2/ai/generate-flashcards",
              params: { topic: "Diabetes", count: 1, save: false },
              headers: @headers
            session.response.status
          end

          mutex.synchronize { statuses.concat(local_statuses) }
        end
      end

      threads.each(&:join)
    end

    assert_equal thread_count * requests_per_thread, statuses.size
    assert_equal V2AiController::RATE_LIMIT_REQUESTS, statuses.count(200)
    assert_equal (thread_count * requests_per_thread) - V2AiController::RATE_LIMIT_REQUESTS, statuses.count(429)
  end

  test "concurrent persistence enforces pending flashcard cap atomically" do
    existing_count = V2AiController::MAX_PENDING_FLASHCARDS_PER_USER - 2
    existing_count.times do |i|
      Flashcard.create!(front: "Seed Q#{i}", back: "Seed A#{i}", status: "waiting_approval", user: @user)
    end

    thread_count = 4
    mutex = Mutex.new
    cv = ConditionVariable.new
    arrived = 0
    statuses = []

    stub_generate = lambda do |_topic, _count, _difficulty|
      mutex.synchronize do
        arrived += 1
        if arrived == thread_count
          cv.broadcast
        else
          cv.wait(mutex, 5)
        end
      end

      [
        { "front" => "Concurrent Q1", "back" => "Concurrent A1" },
        { "front" => "Concurrent Q2", "back" => "Concurrent A2" }
      ]
    end

    GenerativeAiService.stub(:generate_flashcards, stub_generate) do
      threads = thread_count.times.map do
        Thread.new do
          session = ActionDispatch::Integration::Session.new(Rails.application)
          session.post "/v2/ai/generate-flashcards",
            params: { topic: "Diabetes", count: 2, save: true },
            headers: @headers
          mutex.synchronize { statuses << session.response.status }
        end
      end

      threads.each(&:join)
    end

    assert_equal 1, statuses.count(200)
    assert_equal thread_count - 1, statuses.count(422)
    assert_equal V2AiController::MAX_PENDING_FLASHCARDS_PER_USER,
      Flashcard.where(user: @user, status: "waiting_approval").count
  end
end
