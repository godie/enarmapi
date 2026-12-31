require "test_helper"

class UsersControllerTest < ActionDispatch::IntegrationTest
  fixtures :users # Load user fixtures

  setup do
    @admin_user = users(:admin) # Assumes a fixture named 'admin' in users.yml
    @auth_headers = admin_auth_headers(@admin_user)

    # Default attributes for creating/updating users
    @valid_user_attrs = {
      username: "newuser",
      email: "newuser@example.com",
      password: "password123",
      password_confirmation: "password123"
    }
    @invalid_user_attrs = {
      username: "nouser",
      email: "", # Invalid: email is blank
      password: "password123",
      password_confirmation: "password123"
    }
  end

  # --- Authentication Tests ---
  test "should get unauthorized on index without token" do
    get users_url, as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on show without token" do
    get user_url(@admin_user), as: :json # Using admin_user for an existing ID
    assert_response :unauthorized
  end

  test "should get created on create without token" do
    post users_url, params: { user: @valid_user_attrs }, as: :json
    assert_response :created
  end

  test "should get unauthorized on update without token" do
    put user_url(@admin_user), params: { user: @valid_user_attrs }, as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on destroy without token" do
    delete user_url(@admin_user), as: :json
    assert_response :unauthorized
  end

  # --- CRUD Tests (as Admin) ---
  test "should get index when authenticated" do
    get users_url, headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_not_empty response_json["users"], "Response should not be empty"
    # Add more assertions if needed, e.g., checking for specific user fields
  end

  test "index does not expose password_digest or social provider ids" do
    get users_url, headers: @auth_headers, as: :json
    assert_response :success

    JSON.parse(response.body)["users"].each do |user|
      assert_not user.key?("password_digest"), "GET /users leaked password_digest"
      assert_not user.key?("facebook_id"), "GET /users leaked facebook_id"
      assert_not user.key?("google_id"), "GET /users leaked google_id"
      assert user.key?("email_verified"), "GET /users should include email_verified"
      assert user.key?("email_verified_at"), "GET /users should include email_verified_at"
    end
  end

  test "index filters users by role before pagination and includes email_verified status" do
    verified_time = Time.current.change(usec: 0)
    specialist_verified = User.create!(
      name: "Especialista Verificado",
      email: "esp_verificado@example.com",
      username: "esp_verificado",
      password: "password123",
      role: :specialist,
      email_verified_at: verified_time
    )
    specialist_pending = User.create!(
      name: "Especialista Pendiente",
      email: "esp_pendiente@example.com",
      username: "esp_pendiente",
      password: "password123",
      role: :specialist
    )

    get users_url(role: "specialist"), headers: @auth_headers, as: :json
    assert_response :success
    body = JSON.parse(response.body)

    assert_equal 2, body["total_entries"]
    assert_equal [ "specialist" ], body["users"].map { |u| u["role"] }.uniq

    verified_json = body["users"].find { |u| u["id"] == specialist_verified.id }
    pending_json = body["users"].find { |u| u["id"] == specialist_pending.id }

    assert_equal true, verified_json["email_verified"]
    assert_not_nil verified_json["email_verified_at"]
    assert_equal false, pending_json["email_verified"]
    assert_nil pending_json["email_verified_at"]

    get users_url(role: "specialist", q: "pendiente"), headers: @auth_headers, as: :json
    assert_response :success
    filtered_body = JSON.parse(response.body)
    assert_equal 1, filtered_body["total_entries"]
    assert_equal specialist_pending.id, filtered_body["users"].first["id"]
  end

  test "index returns bad_request for invalid role parameter" do
    get users_url(role: "superadmin"), headers: @auth_headers, as: :json
    assert_response :bad_request
    body = JSON.parse(response.body)
    assert_equal "Rol inválido", body["error"]
  end

  test "should create user when authenticated" do
    assert_difference("User.count") do
      post users_url, params: { user: @valid_user_attrs }, headers: @auth_headers, as: :json
    end
    assert_response :created
    response_json = JSON.parse(response.body)
    assert_equal @valid_user_attrs[:email], response_json["email"]
    assert_equal @valid_user_attrs[:username], response_json["username"]
  end

  test "should not create user and return conflict when email already exists" do
    assert_no_difference("User.count") do
      post users_url, params: { user: @valid_user_attrs.merge(email: users(:user_one).email) }, as: :json
    end

    assert_response :conflict
    response_json = JSON.parse(response.body)
    assert_not response_json.key?("token"), "Response must not leak a token for an existing email"
  end

  test "should return conflict for case-insensitive duplicate email when password is valid" do
    assert_no_difference("User.count") do
      post users_url,
           params: { user: @valid_user_attrs.merge(email: "  #{users(:user_one).email.upcase}  ") },
           as: :json
    end

    assert_response :conflict
    response_json = JSON.parse(response.body)
    assert_not response_json.key?("token"), "Response must not leak a token for an existing email"
  end

  test "POST /users and POST /players return 422 for invalid passwords even when email is already registered" do
    existing_email = users(:user_one).email
    invalid_payloads = [
      { email: existing_email, name: "Probe" },
      { email: existing_email.upcase, name: "Probe", password: "", password_confirmation: "" },
      { email: existing_email, name: "Probe", password: "   ", password_confirmation: "   " },
      { email: existing_email, name: "Probe", password: 123456, password_confirmation: 123456 },
      { email: existing_email, name: "Probe", password: "abc\0def", password_confirmation: "abc\0def" }
    ]

    [ users_url, players_url ].each do |endpoint|
      invalid_payloads.each do |payload|
        assert_no_difference("User.count") do
          post endpoint, params: { user: payload }, as: :json
        end
        assert_response :unprocessable_content
      end
    end
  end

  test "should not create user with social provider ids" do
    attrs = @valid_user_attrs.merge(
      facebook_id: "fb_should_be_ignored",
      google_id: "google_should_be_ignored"
    )

    assert_difference("User.count") do
      post users_url, params: { user: attrs }, as: :json
    end

    assert_response :created
    user = User.find_by(email: @valid_user_attrs[:email])
    assert_nil user.facebook_id, "POST /users must not set facebook_id"
    assert_nil user.google_id, "POST /users must not set google_id"
  end

  test "should ignore email_verified_at on create and update" do
    attrs = @valid_user_attrs.merge(email_verified_at: Time.current)

    assert_difference("User.count") do
      post users_url, params: { user: attrs }, as: :json
    end

    assert_response :created
    user = User.find_by(email: @valid_user_attrs[:email])
    assert_not user.email_verified?, "POST /users must not set email_verified_at"

    patch user_url(user),
          params: { user: { name: "Self Verified", email_verified_at: Time.current } },
          headers: player_auth_headers(user), as: :json

    assert_response :success
    assert_not user.reload.email_verified?, "PATCH /users/:id must not set email_verified_at"
  end

  test "should not update user with social provider ids" do
    user_to_update = User.create!(username: "socialids", email: "socialids@example.com", password: "password")

    put user_url(user_to_update),
        params: { user: { facebook_id: "fb_should_be_ignored", google_id: "google_should_be_ignored" } },
        headers: @auth_headers, as: :json

    assert_response :success
    user_to_update.reload
    assert_nil user_to_update.facebook_id, "PUT /users/:id must not set facebook_id"
    assert_nil user_to_update.google_id, "PUT /users/:id must not set google_id"
  end

  test "should not update user with social provider ids as regular user" do
    regular_user = User.create!(username: "regularsocial", email: "regularsocial@example.com", password: "password")

    patch user_url(regular_user),
          params: { user: { name: "Updated Name", facebook_id: "fb_should_be_ignored", google_id: "google_should_be_ignored" } },
          headers: player_auth_headers(regular_user), as: :json

    assert_response :success
    regular_user.reload
    assert_equal "Updated Name", regular_user.name
    assert_nil regular_user.facebook_id, "PATCH /users/:id must not set facebook_id for regular user"
    assert_nil regular_user.google_id, "PATCH /users/:id must not set google_id for regular user"
  end

  test "should preserve existing social provider ids on update for regular user and admin" do
    user_with_social_ids = User.create!(
      username: "linkedsocial",
      email: "linkedsocial@example.com",
      password: "password",
      facebook_id: "existing_fb_id",
      google_id: "existing_google_id"
    )

    patch user_url(user_with_social_ids),
          params: { user: { name: "Self Updated", facebook_id: "fb_hijack", google_id: "google_hijack" } },
          headers: player_auth_headers(user_with_social_ids), as: :json

    assert_response :success
    user_with_social_ids.reload
    assert_equal "Self Updated", user_with_social_ids.name
    assert_equal "existing_fb_id", user_with_social_ids.facebook_id, "PATCH /users/:id must not overwrite facebook_id for regular user"
    assert_equal "existing_google_id", user_with_social_ids.google_id, "PATCH /users/:id must not overwrite google_id for regular user"

    put user_url(user_with_social_ids),
        params: { user: { name: "Admin Updated", facebook_id: "fb_admin_hijack", google_id: "google_admin_hijack" } },
        headers: @auth_headers, as: :json

    assert_response :success
    user_with_social_ids.reload
    assert_equal "Admin Updated", user_with_social_ids.name
    assert_equal "existing_fb_id", user_with_social_ids.facebook_id, "PUT /users/:id must not overwrite facebook_id for admin"
    assert_equal "existing_google_id", user_with_social_ids.google_id, "PUT /users/:id must not overwrite google_id for admin"
  end

  test "should update user whose stored preferences are a JSON string" do
    user_to_update = User.create!(username: "prefsstr", email: "prefsstr@example.com", password: "password")
    user_to_update.update_column(:preferences, '{"theme":"dark"}')

    put user_url(user_to_update),
        params: { user: { preferences: { exam_year: 2026 } } },
        headers: @auth_headers, as: :json

    assert_response :success
    user_to_update.reload
    assert_equal 2026, user_to_update.preferences["exam_year"]
    assert_equal "dark", user_to_update.preferences["theme"], "legacy string keys must survive the merge"
  end

  test "should persist preferences sent as an object" do
    user_to_update = User.create!(username: "prefs", email: "prefs@example.com", password: "password")

    put user_url(user_to_update),
        params: { user: { preferences: {
          priority_category_id: 3,
          exam_year: 2026,
          specialties: [ 1, 2, 5 ]
        } } },
        headers: @auth_headers, as: :json

    assert_response :success
    user_to_update.reload
    assert_equal 3, user_to_update.preferences["priority_category_id"]
    assert_equal 2026, user_to_update.preferences["exam_year"]
    assert_equal [ 1, 2, 5 ], user_to_update.preferences["specialties"]
  end

  test "should merge preferences instead of replacing the saved ones" do
    user_to_update = User.create!(username: "prefsmerge", email: "prefsmerge@example.com", password: "password")
    user_to_update.update!(preferences: { "theme" => "dark", "specialty" => "Cardiología" })

    put user_url(user_to_update),
        params: { user: { preferences: { exam_year: 2026 } } },
        headers: @auth_headers, as: :json

    assert_response :success
    preferences = user_to_update.reload.preferences
    assert_equal 2026, preferences["exam_year"]
    assert_equal "dark", preferences["theme"], "keys not sent must be kept"
    assert_equal "Cardiología", preferences["specialty"], "keys not sent must be kept"
  end

  test "should coerce preferences values to the expected types" do
    user_to_update = User.create!(username: "prefscast", email: "prefscast@example.com", password: "password")

    put user_url(user_to_update),
        params: { user: { preferences: {
          priority_category_id: "7",
          exam_year: "2026",
          specialties: [ "3", "4" ]
        } } },
        headers: @auth_headers, as: :json

    assert_response :success
    preferences = user_to_update.reload.preferences
    assert_equal 7, preferences["priority_category_id"]
    assert_equal 2026, preferences["exam_year"]
    assert_equal [ 3, 4 ], preferences["specialties"]
  end

  test "should ignore unknown preference keys" do
    user_to_update = User.create!(username: "prefsunknown", email: "prefsunknown@example.com", password: "password")

    put user_url(user_to_update),
        params: { user: { preferences: { exam_year: 2026, is_admin: true } } },
        headers: @auth_headers, as: :json

    assert_response :success
    preferences = user_to_update.reload.preferences
    assert_equal 2026, preferences["exam_year"]
    assert_not preferences.key?("is_admin"), "unknown keys must not be stored"
  end

  test "admin can create a user with the role sent" do
    post users_url,
        params: { user: @valid_user_attrs.merge(role: "admin") },
        headers: @auth_headers, as: :json

    assert_response :created
    assert_equal "admin", User.find_by(email: @valid_user_attrs[:email]).role
  end

  test "a player cannot self-assign a role when creating" do
    player = users(:player_one)

    post users_url,
        params: { user: @valid_user_attrs.merge(role: "admin") },
        headers: player_auth_headers(player), as: :json

    assert_response :created
    created = User.find_by!(email: @valid_user_attrs[:email])
    assert_equal "player", created.role
    assert_valid_jwt_for(created, JSON.parse(response.body)["token"])
  end

  test "revoked admin token on create ignores role and returns token for new player" do
    revoked_admin_token = JsonWebToken.encode(
      user_id: @admin_user.id,
      player_id: @admin_user.id,
      ver: @admin_user.token_version
    )
    @admin_user.update_column(:token_version, @admin_user.token_version + 1)

    post users_url,
        params: { user: @valid_user_attrs.merge(role: "admin") },
        headers: { "Authorization" => "Bearer #{revoked_admin_token}" }, as: :json

    assert_response :created
    created = User.find_by!(email: @valid_user_attrs[:email])
    assert_equal "player", created.role
    assert_valid_jwt_for(created, JSON.parse(response.body)["token"])
  end

  test "anonymous create ignores the role" do
    post users_url,
        params: { user: @valid_user_attrs.merge(role: "admin") },
        as: :json

    assert_response :created
    assert_equal "player", User.find_by(email: @valid_user_attrs[:email]).role
  end

  test "index is paginated" do
    get "#{users_url}?page=1", headers: @auth_headers, as: :json
    assert_response :success

    json = JSON.parse(response.body)
    assert_not_nil json["current_page"]
    assert_not_nil json["per_page"]
    assert_not_nil json["total_entries"]
    assert_kind_of Array, json["users"]
  end

  test "index paginates with per_page" do
    get "#{users_url}?page=1&per_page=2", headers: @auth_headers, as: :json
    assert_response :success
    page1 = JSON.parse(response.body)
    assert_equal 2, page1["users"].size
    assert_operator page1["total_entries"], :>, 2

    get "#{users_url}?page=2&per_page=2", headers: @auth_headers, as: :json
    page2 = JSON.parse(response.body)
    assert_equal 2, page2["users"].size

    assert_empty (page1["users"].map { |u| u["id"] } & page2["users"].map { |u| u["id"] }),
                 "pages must not overlap"
  end

  test "index can search by name, email or username" do
    get "#{users_url}?q=#{users(:user_one).email}", headers: @auth_headers, as: :json
    assert_response :success

    users_json = JSON.parse(response.body)["users"]
    assert_equal 1, users_json.size
    assert_equal users(:user_one).email, users_json.first["email"]
  end

  test "should show user when authenticated" do
    # Create a user to show, or use an existing one if not admin
    user_to_show = User.create!(username: "showme", email: "showme@example.com", password: "password")
    get user_url(user_to_show), headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_equal user_to_show.email, response_json["email"]
  end

  test "should update user when authenticated" do
    user_to_update = User.create!(username: "updateme", email: "updateme@example.com", password: "password")
    updated_username = "updated_username"
    put user_url(user_to_update), params: { user: { username: updated_username } }, headers: @auth_headers, as: :json
    assert_response :success
    user_to_update.reload
    assert_equal updated_username, user_to_update.username
  end

  test "should destroy user when authenticated" do
    user_to_destroy = User.create!(username: "deleteme", email: "deleteme@example.com", password: "password")
    assert_difference("User.count", -1) do
      delete user_url(user_to_destroy), headers: @auth_headers, as: :json
    end
    assert_response :no_content
  end

  # --- Validation Tests ---
  test "should not create user with invalid data" do
    assert_no_difference("User.count") do
      post users_url, params: { user: @invalid_user_attrs }, headers: @auth_headers, as: :json
    end
    assert_response :unprocessable_content
    response_json = JSON.parse(response.body)
    assert_equal "email_invalid", response_json["error_code"]
    assert_equal({ "email" => "email_invalid" }, response_json["field_errors"])
    assert response_json["errors"]["email"].present?
  end

  test "POST /users returns structured error_code and field_errors for username, email, and password validation" do
    existing = User.create!(
      username: "drgarcia",
      email: "existing_signup@example.com",
      password: "password123"
    )

    post users_url,
         params: { user: @valid_user_attrs.merge(username: existing.username, email: "other1@example.com") },
         as: :json
    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "username_taken", body["error_code"]
    assert_equal({ "username" => "username_taken" }, body["field_errors"])
    assert body["errors"].present?

    post users_url,
         params: { user: @valid_user_attrs.merge(username: "ab", email: "other2@example.com") },
         as: :json
    assert_response :created
    assert_equal "ab", JSON.parse(response.body)["username"]

    post users_url,
         params: { user: @valid_user_attrs.merge(username: "shortpassuser", email: "other3@example.com", password: "1234", password_confirmation: "1234") },
         as: :json
    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "password_too_short", body["error_code"]
    assert_equal({ "password" => "password_too_short" }, body["field_errors"])

    post users_url,
         params: { user: @valid_user_attrs.merge(username: existing.username, email: "other4@example.com", password: "1234", password_confirmation: "1234") },
         as: :json
    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "validation_failed", body["error_code"]
    assert_equal({ "username" => "username_taken", "password" => "password_too_short" }, body["field_errors"])

    [ 123456, [ "password123" ], "password123\0" ].each_with_index do |invalid_confirmation, idx|
      post users_url,
           params: {
             user: @valid_user_attrs.merge(
               username: "badconf_#{idx}",
               email: "badconf_#{idx}@example.com",
               password: "password123",
               password_confirmation: invalid_confirmation
             )
           },
           as: :json
      assert_response :unprocessable_content
      body = JSON.parse(response.body)
      assert_equal "validation_failed", body["error_code"]
      assert_equal({ "password_confirmation" => "password_invalid" }, body["field_errors"])
    end
  end

  test "POST /users rejects omitted, empty, whitespace-only, non-string, and NUL-byte passwords with 422" do
    invalid_payloads = [
      { email: "lockout-test@example.com", name: "Test User" },
      { email: "empty-pass@example.com", name: "Test User", password: "", password_confirmation: "" },
      { email: "whitespace-pass@example.com", name: "Test User", password: "      ", password_confirmation: "      " },
      { email: "int-pass@example.com", name: "Test User", password: 123456, password_confirmation: 123456 },
      { email: "array-pass@example.com", name: "Test User", password: [ "password123" ], password_confirmation: [ "password123" ] },
      { email: "nul-pass@example.com", name: "Test User", password: "abc\0def", password_confirmation: "abc\0def" }
    ]

    invalid_payloads.each do |payload|
      assert_no_difference("User.count") do
        post users_url, params: { user: payload }, as: :json
      end
      assert_response :unprocessable_content
      response_json = JSON.parse(response.body)
      assert_not response_json.key?("token"), "POST /users must not issue a JWT when password is invalid (#{payload[:email]})"
      assert_nil User.find_by(email: payload[:email])
    end
  end

  test "POST /players rejects omitted, empty, whitespace-only, non-string, and NUL-byte passwords with 422" do
    invalid_payloads = [
      { email: "player-lockout@example.com", name: "Test Player" },
      { email: "player-empty@example.com", name: "Test Player", password: "", password_confirmation: "" },
      { email: "player-ws@example.com", name: "Test Player", password: "      ", password_confirmation: "      " },
      { email: "player-int@example.com", name: "Test Player", password: 123456, password_confirmation: 123456 },
      { email: "player-nul@example.com", name: "Test Player", password: "abc\0def", password_confirmation: "abc\0def" }
    ]

    invalid_payloads.each do |payload|
      assert_no_difference("User.count") do
        post players_url, params: { user: payload }, as: :json
      end
      assert_response :unprocessable_content
      response_json = JSON.parse(response.body)
      assert_not response_json.key?("token"), "POST /players must not issue a JWT when password is invalid (#{payload[:email]})"
      assert_nil User.find_by(email: payload[:email])
    end
  end

  test "existing legacy social user without password_digest can update non-password fields via PATCH /users/:id" do
    legacy_social = users(:player_one)
    assert_nil legacy_social.password_digest

    patch user_url(legacy_social),
          params: { user: { name: "Updated Legacy Social" } },
          headers: player_auth_headers(legacy_social), as: :json

    assert_response :success
    assert_equal "Updated Legacy Social", legacy_social.reload.name
  end

  test "should not update user with invalid data" do
    user_to_update = User.create!(username: "validupdate", email: "validupdate@example.com", password: "password")
    original_email = user_to_update.email
    put user_url(user_to_update), params: { user: { email: "" } }, headers: @auth_headers, as: :json # Invalid: blank email
    assert_response :unprocessable_content
    user_to_update.reload
    assert_equal original_email, user_to_update.email # Ensure email was not changed
  end

  test "should login existing verified user with facebook and link facebook_id" do
    user = User.create!(
      username: "fbuser",
      email: "fbuser@example.com",
      password: "password123",
      email_verified_at: Time.current
    )

    stub_facebook_verification("fb_123", email: user.email, name: "FB User")

    post facebook_login_users_url,
         params: { facebook_access_token: "fb_token_123" },
         as: :json

    assert_response :ok
    response_json = JSON.parse(response.body)
    assert_equal user.email, response_json["email"]
    assert response_json["token"].present?
    assert_equal "fb_123", user.reload.facebook_id
  end

  test "should reject facebook auto-linking when matching unverified email account" do
    user = User.create!(username: "fbunverified", email: "fbunverified@example.com", password: "password123")

    stub_facebook_verification("fb_unverified_1", email: user.email, name: "FB User")

    post facebook_login_users_url,
         params: { facebook_access_token: "fb_token_unverified" },
         as: :json

    assert_response :conflict
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Response must not issue a token for an unverified account"
    assert_nil user.reload.facebook_id
  end

  test "should reject facebook login when verified email account is bound to a different facebook_id" do
    user = User.create!(
      username: "fbconflict",
      email: "fbconflict@example.com",
      password: "password123",
      facebook_id: "fb_existing_1",
      email_verified_at: Time.current
    )

    stub_facebook_verification("fb_other_2", email: user.email, name: "Other FB User")

    post facebook_login_users_url,
         params: { facebook_access_token: "fb_token_conflict" },
         as: :json

    assert_response :conflict
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Response must not issue a token on conflicting facebook_id binding"
    assert_equal "fb_existing_1", user.reload.facebook_id
  end

  test "should reject competing facebook login when another request binds facebook_id first" do
    user = User.create!(
      username: "fbrace",
      email: "fbrace@example.com",
      password: "password123",
      email_verified_at: Time.current
    )
    stale_user = User.find(user.id)
    assert_nil stale_user.facebook_id

    stub_facebook_verification("fb_loser", email: user.email, name: "Competing FB User")
    User.stubs(:find_by).with(facebook_id: "fb_loser").returns(nil)
    User.stubs(:find_by).with("lower(email) = ?", user.email.downcase).returns(stale_user)
    User.where(id: user.id).update_all(facebook_id: "fb_winner")

    post facebook_login_users_url,
         params: { facebook_access_token: "fb_token_loser" },
         as: :json

    assert_response :conflict
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Losing competing request must not issue a token"
    assert_equal "fb_winner", user.reload.facebook_id
  end

  test "should not sign in via facebook when persisting facebook_id fails" do
    user = User.create!(
      username: "fbfail",
      email: "fbfail@example.com",
      password: "password123",
      email_verified_at: Time.current
    )

    stub_facebook_verification("fb_fail_1", email: user.email, name: "FB Fail User")
    User.any_instance.expects(:update).with(facebook_id: "fb_fail_1").returns(false)

    post facebook_login_users_url,
         params: { facebook_access_token: "fb_token_fail" },
         as: :json

    assert_response :unprocessable_content
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Response must not issue a token when facebook_id persistence fails"
    assert_nil user.reload.facebook_id
  end

  test "should scope unverified facebook login strictly to facebook_id" do
    stub_facebook_verification(
      "fb_no_email_1",
      email: "fb_no_email_1@facebook.local",
      name: "FB Sin Correo",
      email_verified: false
    )

    assert_difference("User.count", 1) do
      post facebook_login_users_url,
           params: { facebook_access_token: "fb_token_no_email" },
           as: :json
    end

    assert_response :created
    created_user = User.find_by(facebook_id: "fb_no_email_1")
    assert_not_nil created_user
    assert_not created_user.email_verified?

    assert_no_difference("User.count") do
      post facebook_login_users_url,
           params: { facebook_access_token: "fb_token_no_email" },
           as: :json
    end

    assert_response :ok
    assert_equal created_user.id, JSON.parse(response.body)["id"]
  end

  test "should create user with facebook login when user does not exist" do
    stub_facebook_verification("fb_new_1", email: "newfb@example.com", name: "Nuevo FB")

    assert_difference("User.count", 1) do
      post facebook_login_users_url,
           params: { facebook_access_token: "fb_token_new" },
           as: :json
    end

    assert_response :created
    response_json = JSON.parse(response.body)
    assert_equal "newfb@example.com", response_json["email"]
    assert response_json["token"].present?
    created_user = User.find_by(email: "newfb@example.com")
    assert_equal "fb_new_1", created_user&.facebook_id
    assert created_user&.email_verified?
  end

  test "should reject facebook login without token" do
    post facebook_login_users_url, params: {}, as: :json
    assert_response :bad_request
  end

  test "should reject facebook login when token verification fails" do
    service = mock("facebook_service")
    service.stubs(:verify).raises(Auth::FacebookTokenVerificationService::TokenVerificationError, "inválido")
    Auth::FacebookTokenVerificationService.stubs(:new).returns(service)

    post facebook_login_users_url,
         params: { facebook_access_token: "bad_token" },
         as: :json

    assert_response :unauthorized
  end

  test "should create user with google login and store google_id" do
    stub_google_verification("google_new_1", email: "newgoogle@example.com", name: "Nuevo Google")

    assert_difference("User.count", 1) do
      post google_login_users_url,
           params: { google_id_token: "google_token_new" },
           as: :json
    end

    assert_response :created
    response_json = JSON.parse(response.body)
    assert_equal "newgoogle@example.com", response_json["email"]
    assert response_json["token"].present?
    created_user = User.find_by(email: "newgoogle@example.com")
    assert_equal "google_new_1", created_user&.google_id
    assert created_user&.email_verified?
  end

  test "should link google_id to existing verified user on google login" do
    user = User.create!(
      username: "guser",
      email: "guser@example.com",
      password: "password123",
      email_verified_at: Time.current
    )

    stub_google_verification("google_123", email: user.email, name: "G User")

    post google_login_users_url,
         params: { google_id_token: "google_token_123" },
         as: :json

    assert_response :ok
    assert_equal "google_123", user.reload.google_id
  end

  test "should reject google auto-linking when matching unverified email account" do
    user = User.create!(username: "gunverified", email: "gunverified@example.com", password: "password123")

    stub_google_verification("google_unverified_1", email: "GUnverified@Example.com", name: "G User")

    post google_login_users_url,
         params: { google_id_token: "google_token_unverified" },
         as: :json

    assert_response :conflict
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Response must not issue a token for an unverified account"
    assert_nil user.reload.google_id
  end

  test "should reject google login when verified email account is bound to a different google_id" do
    user = User.create!(
      username: "gconflict",
      email: "gconflict@example.com",
      password: "password123",
      google_id: "google_existing_1",
      email_verified_at: Time.current
    )

    stub_google_verification("google_other_2", email: user.email, name: "Other Google User")

    post google_login_users_url,
         params: { google_id_token: "google_token_conflict" },
         as: :json

    assert_response :conflict
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Response must not issue a token on conflicting google_id binding"
    assert_equal "google_existing_1", user.reload.google_id
  end

  test "should reject competing google login when another request binds google_id first" do
    user = User.create!(
      username: "grace",
      email: "grace@example.com",
      password: "password123",
      email_verified_at: Time.current
    )
    stale_user = User.find(user.id)
    assert_nil stale_user.google_id

    stub_google_verification("google_loser", email: user.email, name: "Competing Google User")
    User.stubs(:find_by).with(google_id: "google_loser").returns(nil)
    User.stubs(:find_by).with("lower(email) = ?", user.email.downcase).returns(stale_user)
    User.where(id: user.id).update_all(google_id: "google_winner")

    post google_login_users_url,
         params: { google_id_token: "google_token_loser" },
         as: :json

    assert_response :conflict
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Losing competing request must not issue a token"
    assert_equal "google_winner", user.reload.google_id
  end

  test "should reject google login when provider reports email_verified false" do
    stub_google_verification(
      "google_unverified_claim",
      email: "unverified-google-claim@example.com",
      name: "Unverified Google",
      email_verified: false
    )

    assert_no_difference("User.count") do
      post google_login_users_url,
           params: { google_id_token: "google_token_unverified_claim" },
           as: :json
    end

    assert_response :unauthorized
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Response must not issue a token when Google email is unverified"
  end

  test "should not sign in via google when persisting google_id fails" do
    user = User.create!(
      username: "gfail",
      email: "gfail@example.com",
      password: "password123",
      email_verified_at: Time.current
    )

    stub_google_verification("google_fail_1", email: user.email, name: "Google Fail User")
    User.any_instance.expects(:update).with(google_id: "google_fail_1").returns(false)

    post google_login_users_url,
         params: { google_id_token: "google_token_fail" },
         as: :json

    assert_response :unprocessable_content
    response_json = JSON.parse(response.body)
    assert response_json["error"].present?
    assert_not response_json.key?("token"), "Response must not issue a token when google_id persistence fails"
    assert_nil user.reload.google_id
  end

  test "should login existing google user by google_id even when email_verified_at is blank" do
    user = User.create!(
      username: "legacygoogle",
      email: "legacygoogle@example.com",
      password: "password123",
      google_id: "google_legacy_1"
    )

    stub_google_verification("google_legacy_1", email: user.email, name: "Legacy Google")

    post google_login_users_url,
         params: { google_id_token: "google_token_legacy" },
         as: :json

    assert_response :ok
    response_json = JSON.parse(response.body)
    assert_equal user.id, response_json["id"]
    assert response_json["token"].present?
  end

  test "GET me/stats includes progress by specialty" do
    player = users(:player_one)
    headers = player_auth_headers(player)

    # Una categoria con 2 preguntas; el jugador responde 1 (correcta).
    category = Category.create!(name: "Cardio Progreso")
    q1 = Question.create!(text: "q1", category: category)
    Question.create!(text: "q2", category: category)
    right = q1.answers.create!(text: "right", is_correct: true)
    UserAnswer.create!(user: player, question: q1, answer: right)

    get me_stats_users_url, headers: headers, as: :json
    assert_response :success

    entry = JSON.parse(response.body)["progress_by_specialty"].find { |s| s["category_id"] == category.id }
    assert_not_nil entry, "stats must include the answered specialty"
    assert_equal "Cardio Progreso", entry["name"]
    assert_equal 1, entry["answered"]
    assert_equal 1, entry["correct"]
    assert_equal 2, entry["total_questions"]
    assert_equal 50.0, entry["progress"]
  end

  test "GET me/stats progress counts distinct questions, not repeated attempts" do
    player = users(:player_one)
    headers = player_auth_headers(player)

    category = Category.create!(name: "Neuro Progreso")
    q1 = Question.create!(text: "q1", category: category)
    Question.create!(text: "q2", category: category)
    right = q1.answers.create!(text: "right", is_correct: true)
    wrong = q1.answers.create!(text: "wrong", is_correct: false)

    # La misma pregunta respondida 3 veces (1 bien, 2 mal) no debe contar x3.
    UserAnswer.create!(user: player, question: q1, answer: right)
    UserAnswer.create!(user: player, question: q1, answer: wrong)
    UserAnswer.create!(user: player, question: q1, answer: wrong)

    get me_stats_users_url, headers: headers, as: :json
    assert_response :success

    entry = JSON.parse(response.body)["progress_by_specialty"].find { |s| s["category_id"] == category.id }
    assert_not_nil entry
    assert_equal 1, entry["answered"], "answered must count distinct questions"
    assert_equal 2, entry["total_questions"]
    assert_equal 50.0, entry["progress"], "progress must use distinct questions"
    assert_equal 0.0, entry["accuracy"], "accuracy must use the last attempt (wrong)"
  end

  test "GET me/stats executes a constant number of SQL queries as specialties and answers grow" do
    player = User.create!(
      email: "stats_queries@example.com",
      password: "password123",
      username: "statsqueries",
      role: :player
    )
    headers = player_auth_headers(player)

    seed_specialty = lambda do |idx|
      cat = Category.create!(name: "Especialidad Constante #{idx} #{SecureRandom.hex(2)}")
      cc = ClinicalCase.create!(name: "Caso Constante #{idx}", description: "desc", category: cat)
      q_case = Question.create!(text: "Q caso #{idx}", clinical_case: cc)
      q_standalone = Question.create!(text: "Q libre #{idx}", category: cat)
      [ q_case, q_standalone ].each do |q|
        right = q.answers.create!(text: "right", is_correct: true)
        wrong = q.answers.create!(text: "wrong", is_correct: false)
        UserAnswer.create!(user: player, question: q, answer: wrong)
        UserAnswer.create!(user: player, question: q, answer: right)
      end
    end

    count_queries = lambda do
      queries = 0
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA"
        queries += 1
      end
      begin
        get me_stats_users_url, headers: headers, as: :json
        assert_response :success
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end
      queries
    end

    seed_specialty.call(1)
    # Warm up schema cache
    get me_stats_users_url, headers: headers, as: :json
    assert_response :success

    queries_with_1_specialty = count_queries.call

    4.times { |i| seed_specialty.call(i + 2) }
    queries_with_5_specialties = count_queries.call

    assert_equal queries_with_1_specialty, queries_with_5_specialties,
                 "GET /users/me/stats must keep a constant SQL query count regardless of specialty count"

    json = JSON.parse(response.body)
    assert_equal 20, json["total_answers"]
    assert_equal 10, json["correct_answers"]
    assert_equal 10, json["incorrect_answers"]
    assert_equal 50.0, json["accuracy_percentage"]
    assert_equal 10, json["questions_answered"]
    assert_equal 5, json["cases_solved"]
    assert_equal 5, json["progress_by_specialty"].size
  end

  test "GET me/contributions returns current user contributions when authenticated" do
    get me_contributions_users_url, headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert response_json.key?("contributions"), "Response must include contributions"
    assert_kind_of Array, response_json["contributions"]
  end

  test "GET me/contributions returns unauthorized without token" do
    get me_contributions_users_url, as: :json
    assert_response :unauthorized
  end

  test "GET me/contributions exposes the rejection reason to the author" do
    user = users(:user_one)
    category = Category.create!(name: "Rechazo Cat #{SecureRandom.hex(3)}")
    ClinicalCase.create!(name: "Rechazado", category: category, status: :rejected,
                         user_id: user.id, rejection_reason: "Falta caso clinico")

    get me_contributions_users_url, headers: admin_auth_headers(user), as: :json
    assert_response :success

    row = JSON.parse(response.body)["contributions"].find { |c| c["name"] == "Rechazado" }
    assert_not_nil row
    assert_equal "Falta caso clinico", row["rejection_reason"]
  end

  test "GET me/contributions returns full draft payload for author clinical cases and question contributions" do
    author = users(:user_one)
    other_user = users(:user_two)
    category = Category.create!(name: "Draft Cat #{SecureRandom.hex(3)}")

    authored_case = ClinicalCase.create!(
      name: "Cetoacidosis en adolescente",
      description: "Paciente de 16 anos con poliuria y polidipsia.",
      category: category,
      status: :rejected,
      user: author,
      rejection_reason: "Falta especificar dosis de insulina.",
      questions_attributes: [
        {
          text: "¿Cual es el manejo inicial prioritario?",
          answers_attributes: [
            { text: "Bicarbonato IV", is_correct: false, description: "" },
            { text: "Solucion salina e insulina IV", is_correct: true, description: "Expandir volumen primero." }
          ]
        }
      ]
    )
    png_bytes = Base64.decode64(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    )
    authored_case.image.attach(
      io: StringIO.new(png_bytes),
      filename: "ecg.png",
      content_type: "image/png"
    )

    other_case = ClinicalCase.create!(
      name: "Caso de otro autor",
      description: "Caso ajeno.",
      category: category,
      status: :published,
      user: other_user,
      questions_attributes: [
        {
          text: "Pregunta ajena",
          answers_attributes: [
            { text: "Clave secreta", is_correct: true, description: "Perla privada" }
          ]
        }
      ]
    )

    contributed_question = other_case.questions.create!(
      text: "¿Que estudio de imagen solicitar?",
      user: author,
      status: :rejected,
      needs_review: true,
      key_confirmation_required: true,
      rejection_reason: "Agregar mas contexto clinico.",
      answers_attributes: [
        { text: "Radiografia", is_correct: false },
        { text: "Tomografia", is_correct: false }
      ]
    )

    get me_contributions_users_url, headers: admin_auth_headers(author), as: :json
    assert_response :success

    body = JSON.parse(response.body)
    case_row = body["contributions"].find { |c| c["id"] == authored_case.id }
    assert_not_nil case_row
    assert_equal category.id, case_row["category_id"]
    assert_equal category.name, case_row["category_name"]
    assert_not_nil case_row["image_url"]
    assert_equal 1, case_row["questions"].size
    assert_equal "¿Cual es el manejo inicial prioritario?", case_row["questions"][0]["text"]
    assert_equal 2, case_row["questions"][0]["answers"].size
    assert_equal false, case_row["questions"][0]["answers"][0]["is_correct"]
    assert_equal true, case_row["questions"][0]["answers"][1]["is_correct"]
    assert_equal "Expandir volumen primero.", case_row["questions"][0]["answers"][1]["description"]

    # No se exponen casos ni claves de otros autores.
    assert_nil body["contributions"].find { |c| c["id"] == other_case.id }

    question_row = body["question_contributions"].find { |q| q["id"] == contributed_question.id }
    assert_not_nil question_row
    assert_equal other_case.id, question_row["clinical_case_id"]
    assert_equal "Caso de otro autor", question_row["clinical_case_name"]
    assert_equal [ "Radiografia", "Tomografia" ], question_row["answers"]
    assert_equal "Agregar mas contexto clinico.", question_row["rejection_reason"]
  end

  test "GET me/contributions excludes foreign-authored questions nested under the author's case" do
    author = users(:user_one)
    foreign = users(:user_two)
    category = Category.create!(name: "Nested #{SecureRandom.hex(3)}")

    owned_case = ClinicalCase.create!(
      name: "Caso del autor",
      description: "Viñeta propia",
      category: category,
      status: :published,
      user: author
    )
    own_question = owned_case.questions.create!(text: "Pregunta propia", status: :published)
    legacy_question = owned_case.questions.create!(text: "Pregunta sin autor", status: :published)
    legacy_question.update_column(:user_id, nil)
    foreign_question = owned_case.questions.create!(
      text: "Pregunta ajena",
      user: foreign,
      status: :published
    )
    foreign_question.answers.create!(text: "Respuesta ajena", is_correct: true, description: "Perla ajena")

    get me_contributions_users_url, headers: admin_auth_headers(author), as: :json
    assert_response :success

    body = JSON.parse(response.body)
    row = body["contributions"].find { |c| c["id"] == owned_case.id }
    assert_not_nil row

    texts = row["questions"].map { |q| q["text"] }
    assert_includes texts, "Pregunta propia"
    assert_includes texts, "Pregunta sin autor"
    assert_not_includes texts, "Pregunta ajena"
  end

  test "GET me/contributions hides the parent case title when the case is no longer visible" do
    author = users(:user_one)
    owner = users(:user_two)
    category = Category.create!(name: "Padre #{SecureRandom.hex(3)}")

    parent = ClinicalCase.create!(name: "Caso padre", description: "d", category: category, status: :published, user: owner)
    contribution = parent.questions.create!(text: "Pregunta aportada", user: author, status: :published)

    get me_contributions_users_url, headers: admin_auth_headers(author), as: :json
    assert_response :success
    assert_equal "Caso padre", JSON.parse(response.body)["question_contributions"].find { |q| q["id"] == contribution.id }["clinical_case_name"]

    # El dueño rechaza el caso: quien aportó la pregunta deja de ver el titulo.
    parent.update!(status: :rejected, rejection_reason: "Ya no corresponde")

    get me_contributions_users_url, headers: admin_auth_headers(author), as: :json
    assert_response :success
    row = JSON.parse(response.body)["question_contributions"].find { |q| q["id"] == contribution.id }
    assert_not_nil row
    assert_equal parent.id, row["clinical_case_id"]
    assert_nil row["clinical_case_name"]
  end

  test "a password user with unverified email recovers via password reset and then links OAuth" do
    user = User.create!(username: "recover217", email: "recover217@example.com",
                        password: "password123", password_confirmation: "password123")
    assert_nil user.email_verified_at

    # 1) El primer intento por Google no auto-vincula ni emite sesion.
    stub_google_verification("google-recover-217", email: user.email, email_verified: true)
    post google_login_users_url, params: { google_id_token: "synthetic" }, as: :json
    assert_response :conflict
    assert_not JSON.parse(response.body).key?("token")
    assert_nil user.reload.google_id

    # 2) La recuperacion de contrasena verifica el correo del usuario.
    raw_token = PasswordResetToken.issue_for(user)
    post "/users/password/reset",
         params: { token: raw_token, password: "nuevaclave123", password_confirmation: "nuevaclave123" },
         as: :json
    assert_response :success
    assert user.reload.email_verified?

    # 3) Con el correo verificado, Google vincula la cuenta y emite sesion.
    stub_google_verification("google-recover-217", email: user.email, email_verified: true)
    post google_login_users_url, params: { google_id_token: "synthetic" }, as: :json
    assert_response :success
    body = JSON.parse(response.body)
    assert body["token"].present?
    assert_equal "google-recover-217", user.reload.google_id
    assert user.authenticate("nuevaclave123"), "la contrasena restablecida sigue vigente tras la vinculacion"
  end

  test "registration checks the 72-byte bcrypt limit before hashing (UTF-8 boundary)" do
    exact = "あ" * 24
    assert_equal 72, exact.bytesize
    assert_difference("User.count", 1) do
      post users_url,
           params: { user: { email: "bytes72@example.com", name: "Test",
                             password: exact, password_confirmation: exact } },
           as: :json
    end
    assert_response :created
    assert User.find_by!(email: "bytes72@example.com").authenticate(exact)

    too_long = "あ" * 25
    assert_operator too_long.bytesize, :>, 72
    assert_no_difference("User.count") do
      post users_url,
           params: { user: { email: "bytes75@example.com", name: "Test",
                             password: too_long, password_confirmation: too_long } },
           as: :json
    end
    assert_response :unprocessable_content
    assert_nil User.find_by(email: "bytes75@example.com")
  end

  test "OAuth signup without a password still works and legacy linked users are unaffected" do
    stub_google_verification("google-new-226", email: "oauth-new-226@example.com", email_verified: true)
    assert_difference("User.count", 1) do
      post google_login_users_url, params: { google_id_token: "synthetic" }, as: :json
    end
    assert_response :created
    created = User.find_by!(email: "oauth-new-226@example.com")
    assert_equal "google-new-226", created.google_id
    assert created.password_digest.present?
  end

  test "a legacy user linked to a provider can sign in and update non-password fields" do
    legacy = users(:player_one)
    legacy.update!(google_id: "google-legacy-226", email_verified_at: Time.current)
    assert_nil legacy.password_digest

    stub_google_verification("google-legacy-226", email: legacy.email, email_verified: true)
    post google_login_users_url, params: { google_id_token: "synthetic" }, as: :json
    assert_response :success

    patch user_url(legacy), params: { user: { name: "Nombre actualizado" } },
          headers: player_auth_headers(legacy), as: :json
    assert_response :success
    assert_equal "Nombre actualizado", legacy.reload.name
    assert_nil legacy.password_digest
  end

  # --- JWT issuance restriction tests ---
  test "GET /users/:id and GET /players/:id omit token for admin and self" do
    target = User.create!(username: "jwtshow", email: "jwtshow@example.com", password: "password123")
    player_headers = player_auth_headers(target)

    JsonWebToken.expects(:encode).never

    [ user_url(target), player_url(target) ].each do |url|
      [ @auth_headers, player_headers ].each do |headers|
        get url, headers: headers, as: :json
        assert_response :success
        body = JSON.parse(response.body)
        assert_equal target.id, body["id"]
        assert_equal target.email, body["email"]
        assert_not body.key?("token"), "GET #{url} must not mint or return a JWT"
      end
    end
  end

  test "PATCH /users/:id and PATCH /players/:id omit token for admin and self" do
    target = User.create!(username: "jwtpatch", email: "jwtpatch@example.com", password: "password123")
    player_headers = player_auth_headers(target)

    JsonWebToken.expects(:encode).never

    [ user_url(target), player_url(target) ].each_with_index do |url, idx|
      patch url, params: { user: { name: "Admin Edit #{idx}" } }, headers: @auth_headers, as: :json
      assert_response :success
      body = JSON.parse(response.body)
      assert_equal target.id, body["id"]
      assert_not body.key?("token"), "Admin PATCH #{url} must not mint or return a JWT"

      patch url, params: { user: { name: "Self Edit #{idx}" } }, headers: player_headers, as: :json
      assert_response :success
      body = JSON.parse(response.body)
      assert_equal target.id, body["id"]
      assert_not body.key?("token"), "Self PATCH #{url} must not mint or return a JWT"
    end
  end

  test "admin POST /users and POST /players omit token" do
    JsonWebToken.expects(:encode).never

    [ users_url, players_url ].each_with_index do |url, idx|
      attrs = @valid_user_attrs.merge(
        username: "admincreated#{idx}",
        email: "admincreated#{idx}@example.com"
      )
      assert_difference("User.count", 1) do
        post url, params: { user: attrs }, headers: @auth_headers, as: :json
      end
      assert_response :created
      body = JSON.parse(response.body)
      assert_equal attrs[:email], body["email"]
      assert_not body.key?("token"), "Admin POST #{url} must not mint or return a JWT"
    end
  end

  test "anonymous POST /users and POST /players return a valid token" do
    [ users_url, players_url ].each_with_index do |url, idx|
      attrs = @valid_user_attrs.merge(
        username: "selfreg#{idx}",
        email: "selfreg#{idx}@example.com"
      )
      assert_difference("User.count", 1) do
        post url, params: { user: attrs }, as: :json
      end
      assert_response :created
      body = JSON.parse(response.body)
      created_user = User.find_by!(email: attrs[:email])
      assert_valid_jwt_for(created_user, body["token"])
    end
  end

  test "POST /users/login returns a valid token" do
    user = User.create!(username: "jwtlogin", email: "jwtlogin@example.com", password: "password123")

    post login_users_url, params: { email: user.email, password: "password123" }, as: :json
    assert_response :ok
    body = JSON.parse(response.body)
    assert_equal user.id, body["id"]
    assert_valid_jwt_for(user, body["token"])
  end

  test "social logins return a valid token for new, existing, and linked verified users" do
    # 1) New Google user
    stub_google_verification("google_jwt_new", email: "google-jwt-new@example.com", name: "Google New")
    post google_login_users_url, params: { google_id_token: "token_new" }, as: :json
    assert_response :created
    new_google_user = User.find_by!(email: "google-jwt-new@example.com")
    assert_valid_jwt_for(new_google_user, JSON.parse(response.body)["token"])

    # 2) Existing Google user
    post google_login_users_url, params: { google_id_token: "token_existing" }, as: :json
    assert_response :ok
    assert_valid_jwt_for(new_google_user, JSON.parse(response.body)["token"])

    # 3) Linked existing verified user via Google
    verified_user = User.create!(
      username: "jwtlink",
      email: "jwtlink@example.com",
      password: "password123",
      email_verified_at: Time.current
    )
    stub_google_verification("google_jwt_link", email: verified_user.email, name: "Google Link")
    post google_login_users_url, params: { google_id_token: "token_link" }, as: :json
    assert_response :ok
    assert_valid_jwt_for(verified_user, JSON.parse(response.body)["token"])

    # 4) Existing Facebook user
    fb_user = User.create!(
      username: "jwtfb",
      email: "jwtfb@example.com",
      password: "password123",
      facebook_id: "fb_jwt_existing"
    )
    stub_facebook_verification("fb_jwt_existing", email: fb_user.email, name: "FB Existing")
    post facebook_login_users_url, params: { facebook_access_token: "fb_token_existing" }, as: :json
    assert_response :ok
    assert_valid_jwt_for(fb_user, JSON.parse(response.body)["token"])
  end

  private

  def assert_valid_jwt_for(user, token)
    assert token.present?, "Expected a non-blank JWT token"
    decoded = JsonWebToken.decode(token)
    assert_not_nil decoded, "Expected token to decode cleanly"
    assert_equal user.id, decoded[:user_id]
    assert_equal user.id, decoded[:player_id]
  end

  test "pre-deploy tokens without ver claim stay valid while token_version is 0" do
    user = User.create!(username: "legacyver", email: "legacyver@example.com", password: "password123")
    assert_equal 0, user.token_version
    legacy_token = JsonWebToken.encode(user_id: user.id, player_id: user.id) # sin 'ver'

    get "/users/me/stats", headers: { "Authorization" => "Bearer #{legacy_token}" }, as: :json
    assert_response :success
  end

  test "tokens are revoked after password change and after password reset" do
    user = User.create!(username: "revokever", email: "revokever@example.com", password: "password123")
    legacy_token = JsonWebToken.encode(user_id: user.id, player_id: user.id) # pre-deploy, sin 'ver'

    post "/users/me/password",
         params: { current_password: "password123", password: "nuevaclave123", password_confirmation: "nuevaclave123" },
         headers: player_auth_headers(user), as: :json
    assert_response :success
    assert_equal 1, user.reload.token_version

    get "/users/me/stats", headers: { "Authorization" => "Bearer #{legacy_token}" }, as: :json
    assert_response :unauthorized

    current_token = JsonWebToken.encode(user_id: user.id, ver: user.token_version)
    get "/users/me/stats", headers: { "Authorization" => "Bearer #{current_token}" }, as: :json
    assert_response :success

    raw_token = PasswordResetToken.issue_for(user)
    post "/users/password/reset",
         params: { token: raw_token, password: "terceraclave", password_confirmation: "terceraclave" },
         as: :json
    assert_response :success
    assert_equal 2, user.reload.token_version

    get "/users/me/stats", headers: { "Authorization" => "Bearer #{current_token}" }, as: :json
    assert_response :unauthorized
  end

  def stub_facebook_verification(facebook_id, email:, name: "Usuario Facebook", email_verified: true)
    service = mock("facebook_service")
    service.stubs(:verify).returns(
      facebook_id: facebook_id,
      email: email,
      name: name,
      email_verified: email_verified
    )
    Auth::FacebookTokenVerificationService.stubs(:new).returns(service)
  end

  test "POST /users/me/password returns a fresh token that works immediately" do
    user = User.create!(username: "freshtoken", email: "freshtoken@example.com", password: "password123")

    post "/users/me/password",
         params: { current_password: "password123", password: "nuevaclave123", password_confirmation: "nuevaclave123" },
         headers: player_auth_headers(user), as: :json
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal "Contrasena actualizada", body["message"]
    assert body["token"].present?
    assert_equal 1, user.reload.token_version

    get "/users/me/stats", headers: { "Authorization" => "Bearer #{body['token']}" }, as: :json
    assert_response :success
  end

  test "concurrent password writes advance token_version monotonically over independent connections" do
    user = User.create!(username: "concurrentver", email: "concurrentver@example.com", password: "password123")
    results = Queue.new
    ready = Queue.new
    go = Queue.new
    threads = [ "clave_uno_123", "clave_dos_123" ].map do |new_password|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          # Ruta sin lock previo (como admin PATCH /users/:id) con instancia
          # independiente: ambas leen la misma version antes de escribir.
          view = User.find(user.id)
          view.password = new_password
          ready << true
          go.pop
          view.save!
        end
      rescue StandardError => e
        results << "#{e.class}: #{e.message}"
      end
    end
    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { go << true }
    threads.each { |t| Timeout.timeout(20) { t.join } }

    assert_equal [], Array.new(results.size) { results.pop }
    assert_equal 2, user.reload.token_version, "ambos writes deben incrementar la version"

    # El token emitido tras el primer cambio (ver=1) queda revocado.
    interim = JsonWebToken.encode(user_id: user.id, player_id: user.id, ver: 1)
    get "/users/me/stats", headers: { "Authorization" => "Bearer #{interim}" }, as: :json
    assert_response :unauthorized
  end

  def stub_google_verification(google_id, email:, name: "Usuario Google", email_verified: true)
    service = mock("google_service")
    service.stubs(:verify).returns(
      google_id: google_id,
      email: email,
      name: name,
      email_verified: email_verified
    )
    Auth::GoogleIdTokenVerificationService.stubs(:new).returns(service)
  end
end
