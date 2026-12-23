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
    assert_equal({ "error" => "No autorizado", "error_code" => "unauthorized" }, JSON.parse(response.body))
  end

  test "should reject invalid bearer token on index" do
    get "/leaderboard", headers: { "Authorization" => "Bearer invalid.token.value" }, as: :json
    assert_response :unauthorized
    assert_equal({ "error" => "No autorizado", "error_code" => "unauthorized" }, JSON.parse(response.body))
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
    assert_equal player.id, player_entry["id"]
    assert_equal 2, player_entry["points"]
  end

  test "v2 national leaderboard includes users with zero points and fallback nickname" do
    zero_user = User.create!(
      email: "zero_lb_#{SecureRandom.hex(4)}@example.com",
      username: nil,
      name: nil,
      password: "password123",
      role: :player
    )

    get "/v2/leaderboard/national", headers: player_auth_headers(zero_user)
    assert_response :success
    json = JSON.parse(response.body)

    assert_equal 0, json["currentUser"]["points"]
    assert_equal "DoctorX", json["currentUser"]["nickname"]
    assert_nil json["currentUser"]["avatar"]
    assert_kind_of Integer, json["currentUser"]["rank"]
    assert_operator json["currentUser"]["rank"], :>=, 1

    matching_entry = json["topPlayers"].find { |entry| entry["rank"] == json["currentUser"]["rank"] }
    assert_not_nil matching_entry
    assert_equal "DoctorX", matching_entry["nickname"]
    assert_equal 0, matching_entry["points"]
    assert_nil matching_entry["avatar"]
  end

  test "v2 national leaderboard breaks score ties deterministically by user id ascending" do
    achievement = Achievement.create!(
      name: "Tie Achievement #{SecureRandom.hex(3)}",
      description: "Test tie-breaker achievement",
      criteria: { type: "manual" },
      points: 5000
    )
    first_user = User.create!(
      email: "tie_first_#{SecureRandom.hex(4)}@example.com",
      username: "tie_first_#{SecureRandom.hex(3)}",
      password: "password123",
      role: :player
    )
    second_user = User.create!(
      email: "tie_second_#{SecureRandom.hex(4)}@example.com",
      username: "tie_second_#{SecureRandom.hex(3)}",
      password: "password123",
      role: :player
    )
    UserAchievement.create!(user: first_user, achievement: achievement)
    UserAchievement.create!(user: second_user, achievement: achievement)

    get "/v2/leaderboard/national", headers: player_auth_headers(first_user)
    assert_response :success
    first_json = JSON.parse(response.body)

    assert_equal 1, first_json["currentUser"]["rank"]
    assert_equal 5000, first_json["currentUser"]["points"]
    assert_equal first_user.username, first_json["topPlayers"][0]["nickname"]
    assert_equal 1, first_json["topPlayers"][0]["rank"]
    assert_equal second_user.username, first_json["topPlayers"][1]["nickname"]
    assert_equal 2, first_json["topPlayers"][1]["rank"]

    get "/v2/leaderboard/national", headers: player_auth_headers(second_user)
    assert_response :success
    second_json = JSON.parse(response.body)

    assert_equal 2, second_json["currentUser"]["rank"]
    assert_equal 5000, second_json["currentUser"]["points"]
  end

  test "v2 national leaderboard truncates topPlayers to 100 and computes accurate rank outside top 100" do
    now = Time.current
    password_digest = BCrypt::Password.create("password123", cost: 4)
    bulk_rows = 105.times.map do |i|
      {
        email: "bulk_lb_#{i}_#{SecureRandom.hex(3)}@example.com",
        username: "bulk_lb_#{i}_#{SecureRandom.hex(3)}",
        password_digest: password_digest,
        role: 0,
        created_at: now,
        updated_at: now
      }
    end
    User.insert_all!(bulk_rows)

    trailing_user = User.create!(
      email: "trailing_lb_#{SecureRandom.hex(4)}@example.com",
      username: "trailing_lb_#{SecureRandom.hex(3)}",
      password: "password123",
      role: :player
    )

    get "/v2/leaderboard/national", headers: player_auth_headers(trailing_user)
    assert_response :success
    json = JSON.parse(response.body)

    assert_equal 100, json["topPlayers"].length
    assert_equal (1..100).to_a, json["topPlayers"].map { |entry| entry["rank"] }
    assert_nil json["topPlayers"].find { |entry| entry["nickname"] == trailing_user.username }

    expected_rank = User.count
    assert_operator expected_rank, :>, 100
    assert_equal expected_rank, json["currentUser"]["rank"]
    assert_equal 0, json["currentUser"]["points"]
  end

  test "v2 national leaderboard caches top 100 snapshot for 60 seconds" do
    memory_store = ActiveSupport::Cache::MemoryStore.new
    player = User.create!(
      email: "cache_lb_#{SecureRandom.hex(4)}@example.com",
      username: "cache_lb_#{SecureRandom.hex(3)}",
      password: "password123",
      role: :player
    )
    high_achievement = Achievement.create!(
      name: "Cache Top #{SecureRandom.hex(3)}",
      description: "Test cached leaderboard achievement",
      criteria: { type: "manual" },
      points: 9999
    )

    Rails.stubs(:cache).returns(memory_store)

    get "/v2/leaderboard/national", headers: player_auth_headers(player)
    assert_response :success
    initial_json = JSON.parse(response.body)
    refute_equal player.username, initial_json["topPlayers"].first["nickname"]

    UserAchievement.create!(user: player, achievement: high_achievement)

    # Within TTL, topPlayers serves the cached snapshot while currentUser reflects live points
    get "/v2/leaderboard/national", headers: player_auth_headers(player)
    assert_response :success
    cached_json = JSON.parse(response.body)
    refute_equal player.username, cached_json["topPlayers"].first["nickname"]
    assert_equal 9999, cached_json["currentUser"]["points"]
    assert_equal 1, cached_json["currentUser"]["rank"]

    travel 61.seconds do
      get "/v2/leaderboard/national", headers: player_auth_headers(player)
      assert_response :success
      refreshed_json = JSON.parse(response.body)
      assert_equal player.username, refreshed_json["topPlayers"].first["nickname"]
      assert_equal 9999, refreshed_json["topPlayers"].first["points"]
    end
  end

  test "v2 national leaderboard rate limits per user and returns 429 with Retry-After" do
    store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = store

    user_one = users(:player_one)
    user_two = users(:user_one)

    V2LeaderboardController::RATE_LIMIT_REQUESTS.times do
      get "/v2/leaderboard/national", headers: player_auth_headers(user_one)
      assert_response :success
    end

    get "/v2/leaderboard/national", headers: player_auth_headers(user_one)
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
    assert_equal "Demasiados intentos. Intenta de nuevo más tarde.", JSON.parse(response.body)["error"]

    # Another authenticated user is not throttled by user_one
    get "/v2/leaderboard/national", headers: player_auth_headers(user_two)
    assert_response :success

    travel 61.seconds do
      get "/v2/leaderboard/national", headers: player_auth_headers(user_one)
      assert_response :success
    end
  ensure
    ApplicationController.rate_limit_store = nil
  end

  test "v2 national leaderboard rejects unauthenticated requests" do
    get "/v2/leaderboard/national"
    assert_response :unauthorized
  end

  test "v2 national leaderboard reads alias points with a single query" do
    user = users(:player_one)
    achievement = achievements(:exams_completed_5)
    UserAchievement.create!(user: user, achievement: achievement)
    correct_question = Question.create!(text: "q", category: categories(:one))
    correct_answer = correct_question.answers.create!(text: "a", is_correct: true)
    UserAnswer.create!(user: user, question: correct_question, answer: correct_answer)

    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
      queries << payload[:name] unless payload[:name] == "SCHEMA"
    end
    begin
      top = V2LeaderboardController.new.send(:fetch_top_players)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_equal 1, queries.count("User Load")
    assert_equal 0, queries.count("Achievement Sum")
    assert_equal 0, queries.count("UserAnswer Count")
    entry = top.find { |item| item[:nickname] == "Player Fixture One" }
    assert_not_nil entry
    assert_equal user.total_points, entry[:points]
  end
end
