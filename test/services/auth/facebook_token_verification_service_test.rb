require "test_helper"

class Auth::FacebookTokenVerificationServiceTest < ActiveSupport::TestCase
  setup do
    ENV["FACEBOOK_APP_ID"] = "app-id"
    ENV["FACEBOOK_APP_SECRET"] = "app-secret"
    @service = Auth::FacebookTokenVerificationService.new
  end

  teardown do
    ENV.delete("FACEBOOK_APP_ID")
    ENV.delete("FACEBOOK_APP_SECRET")
  end

  test "returns user info for a valid token" do
    debug_data = {
      "is_valid" => true,
      "application_id" => "app-id",
      "scopes" => [ "email" ]
    }
    stub_graph(debug_data, "id" => "fb-1", "name" => "FB User", "email" => "fb@example.com")

    info = @service.verify("user-token")

    assert_equal "fb-1", info[:facebook_id]
    assert_equal "fb@example.com", info[:email]
    assert_equal "FB User", info[:name]
    assert_equal true, info[:email_verified]
  end

  test "generates a placeholder email when Facebook omits it" do
    debug_data = { "is_valid" => true, "application_id" => "app-id", "scopes" => [] }
    stub_graph(debug_data, "id" => "fb-2", "name" => "Sin Email")

    info = @service.verify("user-token")

    assert_equal "fb-2@facebook.local", info[:email]
    assert_equal false, info[:email_verified]
  end

  test "treats blank Facebook email as unverified and uses placeholder email" do
    debug_data = { "is_valid" => true, "application_id" => "app-id", "scopes" => [ "email" ] }
    stub_graph(debug_data, "id" => "fb-3", "name" => "Blank Email", "email" => "   ")

    info = @service.verify("user-token")

    assert_equal "fb-3@facebook.local", info[:email]
    assert_equal false, info[:email_verified]
  end

  test "treats email as unverified when email scope is not granted" do
    debug_data = { "is_valid" => true, "application_id" => "app-id", "scopes" => [ "public_profile" ] }
    stub_graph(debug_data, "id" => "fb-4", "name" => "No Scope", "email" => "noscope@example.com")

    info = @service.verify("user-token")

    assert_equal "fb-4@facebook.local", info[:email]
    assert_equal false, info[:email_verified]
  end

  test "raises when token is blank" do
    assert_raises(Auth::FacebookTokenVerificationService::TokenVerificationError) do
      @service.verify("")
    end
  end

  test "raises when configuration is missing" do
    ENV.delete("FACEBOOK_APP_ID")
    service = Auth::FacebookTokenVerificationService.new

    assert_raises(Auth::FacebookTokenVerificationService::TokenVerificationError) do
      service.verify("user-token")
    end
  end

  test "raises when the token is invalid" do
    stub_graph({ "is_valid" => false, "error_message" => "expired" }, {})

    error = assert_raises(Auth::FacebookTokenVerificationService::TokenVerificationError) do
      @service.verify("user-token")
    end
    assert_equal "expired", error.message
  end

  test "raises when the token belongs to another app" do
    stub_graph({ "is_valid" => true, "application_id" => "other-app" }, {})

    assert_raises(Auth::FacebookTokenVerificationService::TokenVerificationError) do
      @service.verify("user-token")
    end
  end

  private

  def stub_graph(debug_data, profile)
    oauth = mock("oauth")
    oauth.stubs(:get_app_access_token).returns("app-token")
    Koala::Facebook::OAuth.stubs(:new).returns(oauth)

    debug_api = mock("debug_api")
    debug_api.stubs(:debug_token).returns("data" => debug_data)

    user_api = mock("user_api")
    user_api.stubs(:get_object).returns(profile)

    Koala::Facebook::API.stubs(:new).with("app-token").returns(debug_api)
    Koala::Facebook::API.stubs(:new).with("user-token").returns(user_api)
  end
end
