require "test_helper"

class V2AiControllerTest < ActionDispatch::IntegrationTest
  fixtures :users
  setup do
    @admin = users(:admin)
    @user = users(:player_one)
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
end
