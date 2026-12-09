require "test_helper"

class Auth::GoogleIdTokenVerificationServiceTest < ActiveSupport::TestCase
  setup do
    @service = Auth::GoogleIdTokenVerificationService.new
  end

  test "returns user info from a valid token payload" do
    validator = mock("validator")
    validator.stubs(:check).returns(
      "sub" => "google-123",
      "email" => "doc@example.com",
      "name" => "Doctor Who",
      "email_verified" => true
    )
    @service.instance_variable_set(:@validator, validator)

    info = @service.verify("token", expected_client_id: "client-id")

    assert_equal "google-123", info[:google_id]
    assert_equal "doc@example.com", info[:email]
    assert_equal "Doctor Who", info[:name]
    assert_equal true, info[:email_verified]
  end

  test "falls back to given_name when name is missing" do
    validator = mock("validator")
    validator.stubs(:check).returns(
      "sub" => "google-456",
      "email" => "doc@example.com",
      "given_name" => "Doc",
      "email_verified" => false
    )
    @service.instance_variable_set(:@validator, validator)

    info = @service.verify("token", expected_client_id: "client-id")

    assert_equal "Doc", info[:name]
    assert_equal false, info[:email_verified]
  end

  test "raises when token is blank" do
    assert_raises(Auth::GoogleIdTokenVerificationService::TokenVerificationError) do
      @service.verify("", expected_client_id: "client-id")
    end
  end

  test "raises when client id is not configured" do
    assert_raises(Auth::GoogleIdTokenVerificationService::TokenVerificationError) do
      @service.verify("token", expected_client_id: nil)
    end
  end

  test "raises when the validator rejects the token" do
    validator = mock("validator")
    validator.stubs(:check).returns(nil)
    validator.stubs(:error).returns("bad token")
    @service.instance_variable_set(:@validator, validator)

    error = assert_raises(Auth::GoogleIdTokenVerificationService::TokenVerificationError) do
      @service.verify("token", expected_client_id: "client-id")
    end
    assert_equal "bad token", error.message
  end
end
