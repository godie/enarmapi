require "test_helper"

class LeaderboardControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :achievements, :user_achievements, :categories, :clinical_cases, :questions, :answers

  setup do
    @user = users(:admin)
    @auth_headers = admin_auth_headers(@user)
  end

  test "should get index" do
    get "/leaderboard", headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_kind_of Array, response_json
  end

  test "v2 national leaderboard and total_points deduplicate repeated correct answers per question" do
    player = User.create!(
      email: "dedupe_lb_#{SecureRandom.hex(4)}@example.com",
      username: "dedupe_lb_#{SecureRandom.hex(3)}",
      password: "password123",
      role: :player
    )
    question_one = questions(:one)
    answer_one = answers(:one)
    question_two = questions(:two)
    answer_three = answers(:three)

    # Answer question_one correctly 3 times and question_two correctly 1 time
    3.times do
      UserAnswer.create!(user: player, question: question_one, answer: answer_one)
    end
    UserAnswer.create!(user: player, question: question_two, answer: answer_three)

    assert_equal 2, player.total_points

    get "/v2/leaderboard/national", headers: player_auth_headers(player), as: :json
    assert_response :success
    json = JSON.parse(response.body)

    assert_equal 2, json["currentUser"]["points"]
    player_entry = json["topPlayers"].find { |entry| entry["nickname"] == player.username }
    assert_not_nil player_entry
    assert_equal 2, player_entry["points"]
  end
end
