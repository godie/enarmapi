require "test_helper"

# Limites por identificador/usuario (nunca emails ni tokens en claro en claves).
# Sin claves reales ni llamadas de red. Ver enarmapi#258.
class RateLimitsTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = @store
    @u1 = users(:player_one)
    @u2 = users(:user_one)
    @h1 = player_auth_headers(@u1)
    @h2 = player_auth_headers(@u2)
  end

  teardown do
    @store.clear
    ApplicationController.rate_limit_store = nil
  end

  def cache_keys
    @store.instance_variable_get(:@data).keys.map(&:to_s)
  end

  test "two users behind one IP are not throttled by each other on login" do
    3.times do
      post "/players/login", params: { email: @u1.email, password: "nope" },
           headers: { "REMOTE_ADDR" => "203.0.113.10" }, as: :json
      assert_response :unauthorized

      post "/players/login", params: { email: @u2.email, password: "nope" },
           headers: { "REMOTE_ADDR" => "203.0.113.10" }, as: :json
      assert_response :unauthorized
    end
  end

  test "login returns 429 with Retry-After after the composite limit" do
    10.times do
      post "/players/login", params: { email: @u1.email, password: "nope" },
           headers: { "REMOTE_ADDR" => "203.0.113.11" }, as: :json
      assert_response :unauthorized
    end
    post "/players/login", params: { email: @u1.email, password: "nope" },
         headers: { "REMOTE_ADDR" => "203.0.113.11" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
  end

  test "two users behind one IP are not throttled by each other on forgot password" do
    3.times do
      post "/users/password/forgot", params: { email: @u1.email },
           headers: { "REMOTE_ADDR" => "203.0.113.20" }, as: :json
      assert_response :success

      post "/users/password/forgot", params: { email: @u2.email },
           headers: { "REMOTE_ADDR" => "203.0.113.20" }, as: :json
      assert_response :success
    end
  end

  test "forgot password returns 429 after the per-email limit" do
    5.times do
      post "/users/password/forgot", params: { email: @u1.email },
           headers: { "REMOTE_ADDR" => "203.0.113.21" }, as: :json
      assert_response :success
    end
    post "/users/password/forgot", params: { email: @u1.email },
         headers: { "REMOTE_ADDR" => "203.0.113.21" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
  end

  test "social logins behind one IP do not block each other" do
    5.times do |i|
      post "/players/google_login", params: { google_id_token: "synthetic-google-#{i}" },
           headers: { "REMOTE_ADDR" => "203.0.113.40" }, as: :json
      assert_response :unauthorized

      post "/players/facebook_login", params: { facebook_access_token: "synthetic-fb-#{i}" },
           headers: { "REMOTE_ADDR" => "203.0.113.40" }, as: :json
      assert_response :unauthorized
    end
  end

  test "cache keys never contain plaintext emails or reset tokens" do
    raw_token = PasswordResetToken.issue_for(@u1)
    post "/users/password/forgot", params: { email: @u1.email },
         headers: { "REMOTE_ADDR" => "203.0.113.50" }, as: :json
    post "/users/password/reset/validate", params: { token: raw_token },
         headers: { "REMOTE_ADDR" => "203.0.113.50" }, as: :json
    post "/players/login", params: { email: @u1.email, password: "nope" },
         headers: { "REMOTE_ADDR" => "203.0.113.50" }, as: :json

    keys = cache_keys.join("\n")
    refute_includes keys, @u1.email
    refute_includes keys, raw_token
  end

  test "validate limiter reads the body token and ignores query variations" do
    raw_token = PasswordResetToken.issue_for(@u1)
    3.times do |i|
      post "/users/password/reset/validate?token=junk-#{i}",
           params: { token: raw_token }, headers: { "REMOTE_ADDR" => "203.0.113.60" }, as: :json
      assert_response :success
      assert_equal true, JSON.parse(response.body)["valid"]
    end
    assert cache_keys.none? { |k| k.include?("junk-") }, "query junk no debe rotar buckets"
  end

  test "validate returns 429 with Retry-After after the per-IP limit with rotating tokens without blocking other IPs" do
    60.times do |i|
      post "/users/password/reset/validate",
           params: { token: "dummy-token-#{i}" },
           headers: { "REMOTE_ADDR" => "203.0.113.100" }, as: :json
      assert_response :success
      assert_equal false, JSON.parse(response.body)["valid"]
    end

    post "/users/password/reset/validate",
         params: { token: "dummy-token-60" },
         headers: { "REMOTE_ADDR" => "203.0.113.100" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]

    post "/users/password/reset/validate",
         params: { token: "dummy-token-other-ip" },
         headers: { "REMOTE_ADDR" => "203.0.113.101" }, as: :json
    assert_response :success
    assert_equal false, JSON.parse(response.body)["valid"]
  end

  test "validate still enforces the per-token limit without blocking other tokens from the same IP" do
    raw_token = PasswordResetToken.issue_for(@u1)
    other_token = PasswordResetToken.issue_for(@u2)

    20.times do
      post "/users/password/reset/validate",
           params: { token: raw_token },
           headers: { "REMOTE_ADDR" => "203.0.113.102" }, as: :json
      assert_response :success
      assert_equal true, JSON.parse(response.body)["valid"]
    end

    post "/users/password/reset/validate",
         params: { token: raw_token },
         headers: { "REMOTE_ADDR" => "203.0.113.102" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]

    post "/users/password/reset/validate",
         params: { token: other_token },
         headers: { "REMOTE_ADDR" => "203.0.113.102" }, as: :json
    assert_response :success
    assert_equal true, JSON.parse(response.body)["valid"]
  end

  test "social limiter handles nested user params and falls back to per-IP when no token" do
    5.times do |i|
      post "/players/google_login", params: { user: { google_id_token: "nested-google-#{i}" } },
           headers: { "REMOTE_ADDR" => "203.0.113.70" }, as: :json
      assert_response :unauthorized
    end
    # Top-level tokens deben usar su propio bucket, no el de ''.
    post "/players/google_login", params: { google_id_token: "top-level-google" },
         headers: { "REMOTE_ADDR" => "203.0.113.70" }, as: :json
    assert_response :unauthorized

    # Sin token, cada IP tiene su propia clave.
    post "/players/google_login", params: {}, headers: { "REMOTE_ADDR" => "203.0.113.71" }, as: :json
    assert_response :bad_request
    post "/players/google_login", params: {}, headers: { "REMOTE_ADDR" => "203.0.113.72" }, as: :json
    assert_response :bad_request
    assert cache_keys.any? { |k| k.include?("ip:203.0.113.71") }
    assert cache_keys.any? { |k| k.include?("ip:203.0.113.72") }
  end

  test "social limiter does not 500 when user is a string and falls back to per-IP" do
    service = mock("google_service")
    service.stubs(:verify).raises(Auth::GoogleIdTokenVerificationService::TokenVerificationError, "inválido")
    Auth::GoogleIdTokenVerificationService.stubs(:new).returns(service)

    post "/players/google_login", params: { user: "abc" },
         headers: { "REMOTE_ADDR" => "203.0.113.90" }, as: :json
    assert_not_equal 500, response.status, "user como cadena no debe provocar 500"
    assert cache_keys.any? { |k| k.include?("ip:203.0.113.90") }
  end

  test "reset and validate treat non-string body tokens as blank (per-IP fallback)" do
    raw_token = PasswordResetToken.issue_for(@u1)
    post "/users/password/reset/validate", params: { token: raw_token },
         headers: { "REMOTE_ADDR" => "203.0.113.80" }, as: :json
    assert_response :success

    3.times do
      post "/users/password/reset/validate", params: { token: [ raw_token ] },
           headers: { "REMOTE_ADDR" => "203.0.113.81" }, as: :json
      assert_response :success
      assert_equal false, JSON.parse(response.body)["valid"]
    end
    assert cache_keys.any? { |k| k.include?("ip:203.0.113.81") }, "fallback debe ser por IP"
    assert cache_keys.none? { |k| k == "tok:#{PasswordResetToken.digest('')}" },
           "no debe compartir el bucket de digest vacío"
  end

  test "reset enforces the per-token limit on body tokens and ignores query variations" do
    raw_token = PasswordResetToken.issue_for(@u1)
    other_token = PasswordResetToken.issue_for(@u2)

    10.times do |i|
      post "/users/password/reset?token=junk-#{i}",
           params: { token: raw_token, password: "corta", password_confirmation: "corta" },
           headers: { "REMOTE_ADDR" => "203.0.113.110" }, as: :json
      assert_response :unprocessable_content
    end

    post "/users/password/reset?token=junk-final",
         params: { token: raw_token, password: "corta", password_confirmation: "corta" },
         headers: { "REMOTE_ADDR" => "203.0.113.110" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]

    post "/users/password/reset",
         params: { token: other_token, password: "corta", password_confirmation: "corta" },
         headers: { "REMOTE_ADDR" => "203.0.113.110" }, as: :json
    assert_response :unprocessable_content

    assert cache_keys.none? { |k| k.include?("junk-") }, "query junk no debe rotar buckets"
    assert cache_keys.none? { |k| k.include?(raw_token) }
  end

  test "reset rejects query-only and non-string body tokens and falls back to per-IP bucket" do
    raw_token = PasswordResetToken.issue_for(@u1)
    token_record = PasswordResetToken.find_by!(token_digest: PasswordResetToken.digest(raw_token))

    post "/users/password/reset?token=#{CGI.escape(raw_token)}",
         params: { password: "nueva123", password_confirmation: "nueva123" },
         headers: { "REMOTE_ADDR" => "203.0.113.111" }, as: :json
    assert_response :bad_request
    assert_nil token_record.reload.used_at
    assert cache_keys.any? { |k| k.include?("ip:203.0.113.111") }

    post "/users/password/reset?token=#{CGI.escape(raw_token)}",
         params: { token: [ raw_token ], password: "nueva123", password_confirmation: "nueva123" },
         headers: { "REMOTE_ADDR" => "203.0.113.112" }, as: :json
    assert_response :bad_request
    assert_nil token_record.reload.used_at
    assert cache_keys.any? { |k| k.include?("ip:203.0.113.112") }

    assert cache_keys.none? { |k| k.include?(raw_token) }
  end

  test "the change password limiter is keyed by authenticated user, not IP" do
    5.times do
      post "/users/me/password",
           params: { current_password: "wrong", password: "nuevaclave123", password_confirmation: "nuevaclave123" },
           headers: @h1.merge("REMOTE_ADDR" => "203.0.113.30"), as: :json
      assert_response :forbidden
    end

    post "/users/me/password",
         params: { current_password: "wrong", password: "nuevaclave123", password_confirmation: "nuevaclave123" },
         headers: @h1.merge("REMOTE_ADDR" => "203.0.113.30"), as: :json
    assert_response :too_many_requests

    post "/users/me/password",
         params: { current_password: "wrong", password: "nuevaclave123", password_confirmation: "nuevaclave123" },
         headers: @h2.merge("REMOTE_ADDR" => "203.0.113.30"), as: :json
    assert_response :forbidden
  end

  test "registration returns 429 with Retry-After after the per-IP limit across /users and /players" do
    10.times do |i|
      endpoint = i.even? ? "/users" : "/players"
      post endpoint,
           params: { user: { email: "ip-limit-#{i}@example.com", password: "password123", password_confirmation: "password123" } },
           headers: { "REMOTE_ADDR" => "203.0.113.100" }, as: :json
      assert_response :created
    end

    post "/users",
         params: { user: { email: "ip-limit-11@example.com", password: "password123", password_confirmation: "password123" } },
         headers: { "REMOTE_ADDR" => "203.0.113.100" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]

    post "/players",
         params: { user: { email: "ip-limit-12@example.com", password: "password123", password_confirmation: "password123" } },
         headers: { "REMOTE_ADDR" => "203.0.113.100" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
  end

  test "registration composite limiter throttles repeated attempts for the same email without blocking another email behind one IP" do
    5.times do
      post "/users",
           params: { user: { email: @u1.email, password: "password123", password_confirmation: "password123" } },
           headers: { "REMOTE_ADDR" => "203.0.113.101" }, as: :json
      assert_response :conflict
    end

    post "/users",
         params: { user: { email: @u1.email.upcase, password: "password123", password_confirmation: "password123" } },
         headers: { "REMOTE_ADDR" => "203.0.113.101" }, as: :json
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]

    post "/players",
         params: { user: { email: "other-student@example.com", password: "password123", password_confirmation: "password123" } },
         headers: { "REMOTE_ADDR" => "203.0.113.101" }, as: :json
    assert_response :created
  end

  test "registration cache keys never contain plaintext emails" do
    email = "privacy-check@example.com"
    post "/users",
         params: { user: { email: email, password: "password123", password_confirmation: "password123" } },
         headers: { "REMOTE_ADDR" => "203.0.113.102" }, as: :json
    assert_response :created

    keys = cache_keys.join("\n")
    refute_includes keys, email
    assert_includes keys, ApplicationController.digest_identifier(email)
  end

  test "registration limiter does not 500 when user is a string and falls back to per-IP" do
    post "/users", params: { user: "abc" },
         headers: { "REMOTE_ADDR" => "203.0.113.103" }, as: :json
    assert_response :bad_request
    assert cache_keys.any? { |k| k.include?("ip:203.0.113.103") }
  end

  test "authenticated admin bypasses registration rate limits" do
    admin_headers = admin_auth_headers(users(:admin)).merge("REMOTE_ADDR" => "203.0.113.104")
    12.times do |i|
      post "/users",
           params: { user: { email: "admin-bulk-#{i}@example.com", password: "password123", password_confirmation: "password123" } },
           headers: admin_headers, as: :json
      assert_response :created
    end
  end
end
