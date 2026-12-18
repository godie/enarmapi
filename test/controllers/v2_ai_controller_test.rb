require "test_helper"

class V2AiControllerTest < ActionDispatch::IntegrationTest
  fixtures :users
  setup do
    @admin = users(:admin)
    @user = users(:player_one)
    @other_user = users(:player_two)
    Rails.cache.clear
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

    assert_response :unprocessable_entity
    assert_includes json_response["error"], V2AiController::MAX_TOPIC_LENGTH.to_s
  end

  test "rejects invalid difficulty without calling AI service" do
    GenerativeAiService.expects(:generate_flashcards).never

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, difficulty: "extremo" },
      headers: player_auth_headers(@user)

    assert_response :unprocessable_entity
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

    assert_response :unprocessable_entity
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
end
