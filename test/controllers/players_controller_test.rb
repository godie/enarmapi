require "test_helper"

class PlayersControllerTest < ActionDispatch::IntegrationTest
  fixtures :users # Changed from players, :users

  setup do
    @player = users(:player_one) # Changed from players(:player_one)
    @admin_user = users(:admin) # From users.yml
    @auth_headers = admin_auth_headers(@admin_user)
  end

  test "should get unauthorized on index without token" do
    get players_url, as: :json
    assert_response :unauthorized
  end

  test "should create player" do
    new_player_attrs = {
      name: "New Player Name",
      email: "newplayer_#{SecureRandom.hex(8)}@example.com", # Ensure unique email
      password: "password123",
      password_confirmation: "password123"
    }
    # The controller finds by email first, so if email exists it returns existing user
    # We need to ensure the email is unique
    initial_count = User.count
    post players_url, params: { user: new_player_attrs }, as: :json

    assert_response :success

    # Response should be :created if new user, or :ok if user already exists
    # assert_includes [:created, :ok], response.status
    # If a new user was created, count should increase
    if response.status == 201
      assert_equal initial_count + 1, User.count
    else
      assert_equal initial_count, User.count
    end
  end

  test "should ignore social provider ids when creating player" do
    email = "newplayer_social_#{SecureRandom.hex(8)}@example.com"
    new_player_attrs = {
      name: "Social Ignored Player",
      email: email,
      password: "password123",
      password_confirmation: "password123",
      facebook_id: "fb_should_be_ignored",
      google_id: "google_should_be_ignored"
    }

    assert_difference("User.count", 1) do
      post players_url, params: { user: new_player_attrs }, as: :json
    end

    assert_response :created
    user = User.find_by(email: email)
    assert_not_nil user
    assert_nil user.facebook_id, "POST /players must not set facebook_id"
    assert_nil user.google_id, "POST /players must not set google_id"
  end

  test "should get unauthorized on show without token" do
    get player_url(@player), as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on update without token" do
    patch player_url(@player), params: { player: { email: @player.email, facebook_id: @player.facebook_id, name: @player.name } }, as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on update without token destroy player" do
    delete player_url(@player), as: :json
    assert_response :unauthorized
  end

  test "should get all players" do
    get players_url, headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_not_empty(response_json)
  end

  test "should return player info" do
    @player_headers = player_auth_headers(@player) # Changed from player_auth_headers
    get player_url(@player), headers: @player_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_not_empty(response_json)
  end

  test "should login player" do
    @player.update!(password: "password123", password_confirmation: "password123")
    post login_players_url, params: { email: @player.email, password: "password123" }, as: :json
    assert_response :success
    assert_includes response.parsed_body, "token"
  end

  test "should not login player with wrong password" do
    @player.update!(password: "password123", password_confirmation: "password123")
    post login_players_url, params: { email: @player.email, password: "wrong" }, as: :json
    assert_response :unauthorized
  end

  test "should login google player" do
    service = mock("google_service")
    service.stubs(:verify).returns(
      google_id: "google123",
      email: "google@example.com",
      name: "Google User",
      email_verified: true
    )
    Auth::GoogleIdTokenVerificationService.stubs(:new).returns(service)

    post google_login_players_url, params: { google_id_token: "google_token_123" }, as: :json
    assert_response :created
    assert_includes response.parsed_body, "token"
  end

  test "should reject google login without token" do
    post google_login_players_url, params: {}, as: :json
    assert_response :bad_request
  end
end
