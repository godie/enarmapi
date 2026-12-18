require "test_helper"

class PasswordResetsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @user = users(:user_one)
  end

  test "requests a reset and always responds 200" do
    assert_difference("PasswordResetToken.count", 1) do
      post "/users/password/forgot", params: { email: @user.email }
    end
    assert_response :success
  end

  test "does not reveal if the email is registered" do
    assert_no_difference("PasswordResetToken.count") do
      post "/users/password/forgot", params: { email: "nadie@example.com" }
    end
    assert_response :success
    assert_equal 1, json_response["message"].scan(/Si el correo/).size
  end

  test "stores a digest, never the token in clear" do
    post "/users/password/forgot", params: { email: @user.email }

    token_record = PasswordResetToken.order(:id).last
    assert_equal 64, token_record.token_digest.length
    assert_equal @user.id, token_record.user_id
    assert_equal @user.email.downcase, token_record.email
    assert token_record.expires_at > Time.current
  end

  test "resets the password with a valid token" do
    raw_token = PasswordResetToken.issue_for(@user)

    post "/users/password/reset",
      params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :success

    @user.reload
    assert @user.authenticate("nueva123")
    assert @user.email_verified?, "Resetting password via emailed token should verify email"
  end

  test "rejects reset and leaves account unchanged when address changes between issuance and reset" do
    @user.update!(email_verified_at: nil)
    original_password_digest = @user.password_digest
    raw_token = PasswordResetToken.issue_for(@user)

    @user.update!(email: "changed-after-issue@example.com")

    post "/users/password/reset/validate", params: { token: raw_token }, as: :json
    assert_response :success
    assert_equal false, json_response["valid"]

    post "/users/password/reset",
      params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :bad_request

    @user.reload
    assert_equal original_password_digest, @user.password_digest, "Password must remain unchanged on address mismatch"
    assert_not @user.authenticate("nueva123")
    assert_not @user.email_verified?, "Email must remain unverified on address mismatch"
    assert_equal "changed-after-issue@example.com", @user.email
  end

  test "rejects outstanding reset tokens without a recorded email and leaves account unchanged" do
    @user.update!(email_verified_at: nil)
    original_password_digest = @user.password_digest
    raw_token = PasswordResetToken.issue_for(@user)
    token_record = PasswordResetToken.order(:id).last
    token_record.update!(email: nil)

    post "/users/password/reset/validate", params: { token: raw_token }, as: :json
    assert_response :success
    assert_equal false, json_response["valid"]

    post "/users/password/reset",
      params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :bad_request

    @user.reload
    assert_equal original_password_digest, @user.password_digest, "Password must remain unchanged for tokens without a recorded email"
    assert_not @user.authenticate("nueva123")
    assert_not @user.email_verified?, "Email must remain unverified for tokens without a recorded email"
    assert_nil token_record.reload.used_at
  end

  test "rejects an invalid token" do
    post "/users/password/reset",
      params: { token: "token-inventado", password: "nueva123", password_confirmation: "nueva123" }
    assert_response :bad_request
  end

  test "rejects a token that was already used" do
    raw_token = PasswordResetToken.issue_for(@user)

    post "/users/password/reset",
      params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :success

    post "/users/password/reset",
      params: { token: raw_token, password: "otra123", password_confirmation: "otra123" }
    assert_response :bad_request
  end

  test "rejects a password that does not match the confirmation" do
    raw_token = PasswordResetToken.issue_for(@user)

    post "/users/password/reset",
      params: { token: raw_token, password: "nueva123", password_confirmation: "otra123" }
    assert_response :unprocessable_entity
  end

  test "validates a token" do
    raw_token = PasswordResetToken.issue_for(@user)

    post "/users/password/reset/validate", params: { token: raw_token }, as: :json
    assert_response :success
    assert_equal true, json_response["valid"]
  end

  test "validate reports a consumed token as invalid" do
    raw_token = PasswordResetToken.issue_for(@user)
    PasswordResetToken.consume(raw_token)

    post "/users/password/reset/validate", params: { token: raw_token }, as: :json
    assert_response :success
    assert_equal false, json_response["valid"]
  end

  test "validates that a consumed token is no longer valid" do
    post "/users/password/forgot", params: { email: @user.email }
    token_record = PasswordResetToken.order(:id).last
    token_record.update!(used_at: Time.current)

    post "/users/password/reset/validate", params: { token: token_record.token_digest }, as: :json
    assert_response :success
    assert_equal false, json_response["valid"]
  end

  test "validate rejects a token passed only in the query string" do
    raw_token = PasswordResetToken.issue_for(@user)

    post "/users/password/reset/validate?token=#{raw_token}", params: {}, as: :json
    assert_response :success
    assert_equal false, json_response["valid"]
  end

  test "validate reports an expired token as invalid" do
    raw_token = PasswordResetToken.issue_for(@user)
    token_record = PasswordResetToken.find_by!(token_digest: PasswordResetToken.digest(raw_token))
    token_record.update!(expires_at: 1.minute.ago)

    post "/users/password/reset/validate", params: { token: raw_token }, as: :json
    assert_response :success
    assert_equal false, json_response["valid"]
  end

  test "rejects an expired token on reset" do
    raw_token = PasswordResetToken.issue_for(@user)
    token_record = PasswordResetToken.find_by!(token_digest: PasswordResetToken.digest(raw_token))
    token_record.update!(expires_at: 1.minute.ago)

    post "/users/password/reset",
      params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :bad_request
  end

  test "does not expose validate over GET" do
    raw_token = PasswordResetToken.issue_for(@user)

    get "/users/password/reset/validate", params: { token: raw_token }
    assert_response :not_found
  end

  test "an invalid password does not burn the reset token (can retry)" do
    raw_token = PasswordResetToken.issue_for(@user)
    token_record = PasswordResetToken.order(:id).last

    post "/users/password/reset",
         params: { token: raw_token, password: "corta", password_confirmation: "corta" }
    assert_response :unprocessable_entity
    assert_nil token_record.reload.used_at, "una validacion fallida no debe consumir el token"

    # El mismo token todavia sirve con una contrasena valida.
    post "/users/password/reset",
         params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :success
    assert @user.reload.authenticate("nueva123")
    assert token_record.reload.used_at.present?
  end

  test "a NUL byte password in reset is 422 and does not burn the token" do
    raw_token = PasswordResetToken.issue_for(@user)
    token_record = PasswordResetToken.order(:id).last

    post "/users/password/reset",
         params: { token: raw_token, password: "abc\0def", password_confirmation: "abc\0def" }
    assert_response :unprocessable_entity
    assert_nil token_record.reload.used_at
  end
end
