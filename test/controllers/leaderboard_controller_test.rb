require "test_helper"

class LeaderboardControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :achievements, :user_achievements, :categories, :clinical_cases, :questions, :answers

  setup do
    @user = users(:admin)
    @auth_headers = admin_auth_headers(@user)
  end

  test "should reject unauthenticated request to index" do
    get "/leaderboard", as: :json
    assert_response :unauthorized
    assert_equal({ "error" => "No autorizado" }, JSON.parse(response.body))
  end

  test "should reject invalid bearer token on index" do
    get "/leaderboard", headers: { "Authorization" => "Bearer invalid.token.value" }, as: :json
    assert_response :unauthorized
    assert_equal({ "error" => "No autorizado" }, JSON.parse(response.body))
  end

  test "should get index with minimized fields and display fallbacks" do
    user_with_username = User.create!(
      email: "lb_named_#{SecureRandom.hex(4)}@example.com",
      name: "Secret Real Name",
      username: "public_handle",
      password: "password123",
      role: :player
    )
    user_with_blank_username = User.create!(
      email: "lb_blank_#{SecureRandom.hex(4)}@example.com",
      name: "Fallback Name",
      username: "   ",
      password: "password123",
      role: :player
    )
    user_without_identity = User.create!(
      email: "lb_anon_#{SecureRandom.hex(4)}@example.com",
      name: nil,
      username: nil,
      password: "password123",
      role: :player
    )

    UserAchievement.create!(user: user_with_username, achievement: achievements(:category_urgencias_expert), achieved_at: Time.current)
    UserAchievement.create!(user: user_with_blank_username, achievement: achievements(:exams_completed_5), achieved_at: Time.current)
    UserAchievement.create!(user: user_without_identity, achievement: achievements(:exams_completed_1), achieved_at: Time.current)

    get "/leaderboard", headers: player_auth_headers(user_with_username), as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_kind_of Array, response_json
    assert_equal 4, response_json.size

    response_json.each do |entry|
      assert_equal %w[total_points username], entry.keys.sort
      assert_not entry.key?("id")
      assert_not entry.key?("name")
    end

    assert_equal(
      [
        { "username" => "public_handle", "total_points" => 75 },
        { "username" => "Fallback Name", "total_points" => 50 }
      ],
      response_json.first(2)
    )

    tied_entries = response_json.last(2)
    assert_equal(
      [
        { "username" => "DoctorX", "total_points" => 10 },
        { "username" => "Player Fixture One", "total_points" => 10 }
      ],
      tied_entries.sort_by { |entry| entry["username"] }
    )
  end

  test "should get index for authenticated admin" do
    get "/leaderboard", headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_equal(
      [ { "username" => "Player Fixture One", "total_points" => 10 } ],
      response_json
    )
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
