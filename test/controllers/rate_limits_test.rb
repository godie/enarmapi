require "test_helper"

# Limites por identificador/usuario (no por IP compartida). Sin claves reales.
# Ver enarmapi#258.
class RateLimitsTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @previous_store = ApplicationController.rate_limit_store
    ApplicationController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new
    @u1 = users(:player_one)
    @u2 = users(:user_one)
    @h1 = player_auth_headers(@u1)
    @h2 = player_auth_headers(@u2)
  end

  teardown do
    ApplicationController.rate_limit_store = @previous_store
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

    # Otro usuario detras de la misma IP no queda bloqueado.
    post "/users/me/password",
         params: { current_password: "wrong", password: "nuevaclave123", password_confirmation: "nuevaclave123" },
         headers: @h2.merge("REMOTE_ADDR" => "203.0.113.30"), as: :json
    assert_response :forbidden
  end
end
