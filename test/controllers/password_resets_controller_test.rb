require "test_helper"
require "timeout"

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

  test "uses canonical default origin when APP_URL is blank on forgot password" do
    original_app_url = ENV["APP_URL"]
    ENV["APP_URL"] = "   "

    assert_difference("PasswordResetToken.count", 1) do
      post "/users/password/forgot", params: { email: @user.email }
    end
    assert_response :success
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "returns identical 503 for registered and unregistered emails when APP_URL is invalid without issuing token or calling mailer" do
    original_app_url = ENV["APP_URL"]
    PasswordResetMailer.expects(:reset_password).never

    [ "https://@evil.example.com", "http://enarm.test", "https://enarm.test:65536" ].each do |bad_app_url|
      ENV["APP_URL"] = bad_app_url

      assert_no_difference("PasswordResetToken.count") do
        post "/users/password/forgot", params: { email: @user.email }
      end
      assert_response :service_unavailable
      registered_body = json_response

      assert_no_difference("PasswordResetToken.count") do
        post "/users/password/forgot", params: { email: "nadie@example.com" }
      end
      assert_response :service_unavailable
      unregistered_body = json_response

      assert_equal({ "error" => ApplicationController::FRONTEND_ORIGIN_UNAVAILABLE_ERROR }, registered_body)
      assert_equal registered_body, unregistered_body
    end
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "returns 503 in production when APP_URL uses loopback HTTP on forgot password" do
    original_app_url = ENV["APP_URL"]
    ENV["APP_URL"] = "http://localhost:5173"
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))
    PasswordResetMailer.expects(:reset_password).never

    assert_no_difference("PasswordResetToken.count") do
      post "/users/password/forgot", params: { email: @user.email }
    end
    assert_response :service_unavailable
    assert_equal ApplicationController::FRONTEND_ORIGIN_UNAVAILABLE_ERROR, json_response["error"]
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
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

  test "repeated POST validation does not consume the token, then reset does" do
    raw_token = PasswordResetToken.issue_for(@user)
    record = PasswordResetToken.find_by!(token_digest: PasswordResetToken.digest(raw_token))

    3.times do
      post "/users/password/reset/validate", params: { token: raw_token }, as: :json
      assert_response :success
      assert_equal true, json_response["valid"]
      assert_nil record.reload.used_at
    end

    post "/users/password/reset",
         params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" },
         as: :json
    assert_response :success
    assert record.reload.used_at.present?
  end

  test "validate prioritizes body over query string and ignores non-string tokens" do
    raw_token = PasswordResetToken.issue_for(@user)

    # Cuerpo valido, query con basura: gana el cuerpo.
    post "/users/password/reset/validate?token=basura", params: { token: raw_token }, as: :json
    assert_response :success
    assert_equal true, json_response["valid"]

    # Cuerpo no string aunque la query tenga el token valido: invalido.
    post "/users/password/reset/validate?token=#{CGI.escape(raw_token)}",
         params: { token: [ raw_token ] }, as: :json
    assert_response :success
    assert_equal false, json_response["valid"]
    assert_nil PasswordResetToken.find_by!(token_digest: PasswordResetToken.digest(raw_token)).used_at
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

  test "empty password and absent confirmation are 422 and keep the token usable" do
    raw_token = PasswordResetToken.issue_for(@user)
    token_record = PasswordResetToken.order(:id).last

    [ { password: "", password_confirmation: "" }, { password: "nueva123" } ].each do |extra|
      post "/users/password/reset", params: { token: raw_token }.merge(extra)
      assert_response :unprocessable_entity
      assert_nil token_record.reload.used_at
    end
    post "/users/password/reset",
         params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :success
  end

  test "UTF-8 password over 72 bytes is rejected, then the same token works with a valid one" do
    raw_token = PasswordResetToken.issue_for(@user)
    token_record = PasswordResetToken.order(:id).last
    long = "á" * 37 # 74 bytes

    post "/users/password/reset",
         params: { token: raw_token, password: long, password_confirmation: long }
    assert_response :unprocessable_entity
    assert_nil token_record.reload.used_at

    post "/users/password/reset",
         params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :success
    assert @user.reload.authenticate("nueva123")
  end

  test "a failure after saving the user rolls back the digest and the verification flag" do
    raw_token = PasswordResetToken.issue_for(@user)
    token_record = PasswordResetToken.find_by!(token_digest: PasswordResetToken.digest(raw_token))
    @user.update!(email_verified_at: nil)
    original_digest = @user.password_digest

    PasswordResetToken.any_instance.stubs(:update!).raises(StandardError, "fallo al marcar token")

    post "/users/password/reset",
         params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :internal_server_error

    @user.reload
    assert_equal original_digest, @user.password_digest, "el digest debe revertirse"
    assert_nil @user.email_verified_at, "la verificacion debe revertirse"
    assert_nil token_record.reload.used_at, "el token no debe quedar consumido"
  end

  test "issuing a second reset token invalidates prior usable reset tokens for the same user" do
    other_user = users(:player_one)
    other_token = PasswordResetToken.issue_for(other_user)

    first_token = PasswordResetToken.issue_for(@user)
    second_token = PasswordResetToken.issue_for(@user)

    post "/users/password/reset/validate", params: { token: first_token }, as: :json
    assert_response :success
    assert_equal false, json_response["valid"]

    post "/users/password/reset",
         params: { token: first_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :bad_request

    post "/users/password/reset/validate", params: { token: second_token }, as: :json
    assert_response :success
    assert_equal true, json_response["valid"]

    post "/users/password/reset/validate", params: { token: other_token }, as: :json
    assert_response :success
    assert_equal true, json_response["valid"]
  end

  test "completing a password reset increments token_version and invalidates pre-reset JWTs" do
    pre_reset_headers = player_auth_headers(@user)
    initial_version = @user.token_version

    get user_url(@user), headers: pre_reset_headers, as: :json
    assert_response :success

    raw_token = PasswordResetToken.issue_for(@user)
    post "/users/password/reset",
         params: { token: raw_token, password: "nueva123", password_confirmation: "nueva123" }
    assert_response :success

    @user.reload
    assert_equal initial_version + 1, @user.token_version

    get user_url(@user), headers: pre_reset_headers, as: :json
    assert_response :unauthorized
    assert_equal "No autorizado", json_response["error"]

    post login_users_url, params: { email: @user.email, password: "nueva123" }, as: :json
    assert_response :success
    fresh_token = json_response["token"]
    assert_equal @user.token_version, JsonWebToken.decode(fresh_token)[:ver]

    get user_url(@user), headers: { "Authorization" => "Bearer #{fresh_token}" }, as: :json
    assert_response :success
  end

  test "failed password reset does not increment token_version or invalidate existing JWTs" do
    headers = player_auth_headers(@user)
    initial_version = @user.token_version
    raw_token = PasswordResetToken.issue_for(@user)

    post "/users/password/reset",
         params: { token: raw_token, password: "corta", password_confirmation: "corta" }
    assert_response :unprocessable_entity

    assert_equal initial_version, @user.reload.token_version
    get user_url(@user), headers: headers, as: :json
    assert_response :success
  end

  test "rate limits POST /users/password/forgot with 429 JSON while keeping generic 200 under the limit" do
    PasswordResetsController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new

    5.times do
      post "/users/password/forgot", params: { email: "nadie@example.com" }, as: :json
      assert_response :success
    end

    post "/users/password/forgot", params: { email: "nadie@example.com" }, as: :json
    assert_response :too_many_requests
    assert json_response["error"].present?
  ensure
    PasswordResetsController.rate_limit_store = nil
  end

  test "rate limits POST /users/password/reset with 429 JSON" do
    PasswordResetsController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new

    10.times do
      post "/users/password/reset",
           params: { token: "invalido", password: "nueva123", password_confirmation: "nueva123" },
           as: :json
      assert_response :bad_request
    end

    post "/users/password/reset",
         params: { token: "invalido", password: "nueva123", password_confirmation: "nueva123" },
         as: :json
    assert_response :too_many_requests
    assert json_response["error"].present?
  ensure
    PasswordResetsController.rate_limit_store = nil
  end

  test "rate limits POST /users/password/reset/validate with 429 JSON" do
    PasswordResetsController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new
    raw_token = PasswordResetToken.issue_for(@user)

    20.times do
      post "/users/password/reset/validate", params: { token: raw_token }, as: :json
      assert_response :success
    end

    post "/users/password/reset/validate", params: { token: raw_token }, as: :json
    assert_response :too_many_requests
    assert json_response["error"].present?
  ensure
    PasswordResetsController.rate_limit_store = nil
  end
end

# Dos resets concurrentes con el MISMO token: solo uno debe ganar.
# Sin transaccion envolvente: cada hilo usa su propia conexion.
class PasswordResetConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  fixtures :users

  setup do
    @user = users(:user_one)
    @raw_token = PasswordResetToken.issue_for(@user)
  end

  teardown do
    PasswordResetToken.where(user_id: @user.id).delete_all
  end

  test "two concurrent resets with the same token: exactly one wins" do
    ready = Queue.new
    go = Queue.new
    results = Queue.new
    threads = [ "clave_uno", "clave_dos" ].map do |name|
      Thread.new do
        session = ActionDispatch::Integration::Session.new(Rails.application)
        ready << true
        go.pop
        session.post("/users/password/reset", params: {
          token: @raw_token, password: name, password_confirmation: name
        })
        results << [ session.response.status, session.response.body ]
      ensure
        go << true # desbloquear al hermano si la barrera falla
      end
    end
    begin
      threads.each { |_t| Timeout.timeout(10) { ready.pop } }
      threads.each { |_t| go << true }
      threads.each { |t| Timeout.timeout(20) { t.join } }
    ensure
      threads.each do |t|
        go << true unless t.join(0.1)
        t.kill unless t.join(0.1)
      end
    end

    outcomes = Array.new(results.size) { results.pop }
    assert_equal [ 200, 400 ].sort, outcomes.map(&:first).sort, "resultados: #{outcomes.inspect}"
    @user.reload
    assert !!@user.authenticate("clave_uno") ^ !!@user.authenticate("clave_dos"),
           "solo una de las dos claves debe estar activa"
    assert PasswordResetToken.where(user_id: @user.id, used_at: nil).count.zero?,
           "el token debe quedar consumido exactamente una vez"
  end
end
