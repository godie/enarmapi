require "test_helper"

class V2AdminControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = User.create!(email: "admin-v2@example.com", password: "password123", username: "adminv2", role: :admin)
    @player = User.create!(email: "player-v2@example.com", password: "password123", username: "playerv2")
    @admin_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: @admin.id)}" }
    @player_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: @player.id)}" }
  end

  test "admin stats returns global counters" do
    get "/v2/admin/stats", headers: @admin_headers
    assert_response :success

    json = JSON.parse(response.body)
    assert json.key?("totalUsers")
    assert json.key?("activeUsersToday")
    assert json.key?("newSubscriptions")
    assert_operator json["totalUsers"], :>=, 2
  end

  test "admin stats counts users active today" do
    category = Category.create!(name: "Admin Stats Category")
    question = Question.create!(text: "q", category: category)
    answer = question.answers.create!(text: "a", is_correct: true)

    get "/v2/admin/stats", headers: @admin_headers
    before = JSON.parse(response.body)["activeUsersToday"]

    UserAnswer.create!(user: @player, question: question, answer: answer)

    get "/v2/admin/stats", headers: @admin_headers
    assert_equal before + 1, JSON.parse(response.body)["activeUsersToday"]
  end

  test "admin stats rejects non admin users" do
    get "/v2/admin/stats", headers: @player_headers
    assert_response :forbidden
  end

  test "admin stats requires authentication" do
    get "/v2/admin/stats"
    assert_response :unauthorized
  end
end
