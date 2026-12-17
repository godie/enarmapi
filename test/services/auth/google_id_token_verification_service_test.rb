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

  test "treats non-boolean or missing email_verified claims as unverified" do
    validator = mock("validator")
    validator.stubs(:check).returns(
      "sub" => "google-789",
      "email" => "doc@example.com",
      "name" => "String Claim",
      "email_verified" => "true"
    )
    @service.instance_variable_set(:@validator, validator)

    info = @service.verify("token", expected_client_id: "client-id")
    assert_equal false, info[:email_verified]

    validator.stubs(:check).returns(
      "sub" => "google-790",
      "email" => "doc@example.com",
      "name" => "Missing Claim"
    )
    info = @service.verify("token", expected_client_id: "client-id")
    assert_equal false, info[:email_verified]
  end

  test "treats blank email as unverified even when email_verified is true" do
    validator = mock("validator")
    validator.stubs(:check).returns(
      "sub" => "google-791",
      "email" => "   ",
      "name" => "Blank Email",
      "email_verified" => true
    )
    @service.instance_variable_set(:@validator, validator)

    info = @service.verify("token", expected_client_id: "client-id")
    assert_nil info[:email]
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
    validator.stubs(:check).raises(GoogleIDToken::AudienceMismatchError, "Token audience mismatch")
    @service.instance_variable_set(:@validator, validator)

    error = assert_raises(Auth::GoogleIdTokenVerificationService::TokenVerificationError) do
      @service.verify("token", expected_client_id: "client-id")
    end
    assert_equal "Token audience mismatch", error.message
  end

  test "raises TokenVerificationError for an expired token" do
    validator = mock("validator")
    validator.stubs(:check).raises(GoogleIDToken::ExpiredTokenError, "Token signature is expired")
    @service.instance_variable_set(:@validator, validator)

    assert_raises(Auth::GoogleIdTokenVerificationService::TokenVerificationError) do
      @service.verify("token", expected_client_id: "client-id")
    end
  end
end
