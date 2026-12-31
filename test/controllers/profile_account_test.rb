require "test_helper"

# Cambio de contrasena y de username del jugador autenticado.
# Ver enarmapi#200.
class ProfileAccountTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @user = User.create!(
      name: "Perfil User",
      email: "perfil-#{SecureRandom.hex(3)}@example.com",
      username: "perfil_#{SecureRandom.hex(3)}",
      password: "password123",
      password_confirmation: "password123"
    )
    @headers = admin_auth_headers(@user)
  end

  # --- POST /users/me/password ---
  test "change password requires authentication" do
    post me_password_users_url, params: { current_password: "password123", password: "nuevaclave", password_confirmation: "nuevaclave" }, as: :json
    assert_response :unauthorized
  end

  test "change password with a wrong current_password is 403" do
    post me_password_users_url, params: { current_password: "mala", password: "nuevaclave", password_confirmation: "nuevaclave" }, headers: @headers, as: :json
    assert_response :forbidden
    body = JSON.parse(response.body)
    assert_equal "current_password_incorrect", body["error_code"]
    assert_equal({ "current_password" => "current_password_incorrect" }, body["field_errors"])
    assert body["error"].present?
    assert @user.reload.authenticate("password123"), "la contrasena no debe cambiar"
  end

  test "change password with a too short password is 422" do
    post me_password_users_url, params: { current_password: "password123", password: "corta", password_confirmation: "corta" }, headers: @headers, as: :json
    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "validation_failed", body["error_code"]
    assert_equal({ "password" => "password_too_short" }, body["field_errors"])
    assert body["errors"].present?
    assert @user.reload.authenticate("password123")
  end

  test "change password with a mismatched confirmation is 422" do
    post me_password_users_url, params: { current_password: "password123", password: "nuevaclave", password_confirmation: "otra" }, headers: @headers, as: :json
    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "validation_failed", body["error_code"]
    assert_equal({ "password_confirmation" => "password_confirmation_mismatch" }, body["field_errors"])
    assert body["errors"].present?
    assert @user.reload.authenticate("password123")
  end

  test "change password with the same password is 422" do
    post me_password_users_url, params: { current_password: "password123", password: "password123", password_confirmation: "password123" }, headers: @headers, as: :json
    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "password_same_as_current", body["error_code"]
    assert_equal({ "password" => "password_same_as_current" }, body["field_errors"])
    assert body["error"].present?
  end

  test "change password succeeds and returns a fresh token for the client" do
    post me_password_users_url, params: { current_password: "password123", password: "nuevaclave", password_confirmation: "nuevaclave" }, headers: @headers, as: :json
    assert_response :success

    body = JSON.parse(response.body)
    assert body["token"].present?, "el cliente debe recibir un JWT vigente tras cambiar la clave"
    assert_not body.key?("email")
    assert_not body.key?("password_digest")

    @user.reload
    assert @user.authenticate("nuevaclave")
    assert_not @user.authenticate("password123")
  end

  # --- PATCH /users/me/username ---
  test "change username requires authentication" do
    patch me_username_users_url, params: { username: "nuevo_nombre" }, as: :json
    assert_response :unauthorized
  end

  test "first username change is free" do
    assert_nil @user.username_changed_at

    patch me_username_users_url, params: { username: "nuevo_nombre" }, headers: @headers, as: :json
    assert_response :success

    @user.reload
    assert_equal "nuevo_nombre", @user.username
    assert @user.username_changed_at.present?
  end

  test "second username change within 30 days is 422 with next_change_at" do
    @user.update!(username_changed_at: 10.days.ago)
    original_username = @user.username

    patch me_username_users_url, params: { username: "otro_nombre" }, headers: @headers, as: :json
    assert_response :unprocessable_content

    body = JSON.parse(response.body)
    assert_equal "username_cooldown", body["error_code"]
    assert_equal({ "username" => "username_cooldown" }, body["field_errors"])
    assert body["error"].present?
    assert body["next_change_at"].present?, "debe devolver next_change_at"
    assert_equal original_username, @user.reload.username, "el username no debe cambiar"
  end

  test "username change is allowed after 30 days" do
    @user.update!(username_changed_at: 31.days.ago)

    patch me_username_users_url, params: { username: "otro_nombre" }, headers: @headers, as: :json
    assert_response :success
    assert_equal "otro_nombre", @user.reload.username
  end

  test "username change with an invalid format is 422" do
    [ "a", "con espacios", "mal@caracter" ].each do |invalid_username|
      patch me_username_users_url, params: { username: invalid_username }, headers: @headers, as: :json
      assert_response :unprocessable_content
      body = JSON.parse(response.body)
      assert_equal "username_invalid", body["error_code"]
      assert_equal({ "username" => "username_invalid" }, body["field_errors"])
      assert body["errors"].present?
    end
  end

  test "username change to one already taken (different case) is 422" do
    User.create!(email: "tomado-#{SecureRandom.hex(3)}@example.com", username: "Username_Tomado", password: "password123")

    patch me_username_users_url, params: { username: "username_tomado" }, headers: @headers, as: :json
    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "username_taken", body["error_code"]
    assert_equal({ "username" => "username_taken" }, body["field_errors"])
    assert body["errors"].present?
  end

  test "user_json exposes username_changed_at and username_changeable_at" do
    get user_url(@user), headers: @headers, as: :json
    assert_response :success

    body = JSON.parse(response.body)
    assert body.key?("username_changed_at")
    assert body.key?("username_changeable_at")
    assert_nil body["username_changed_at"], "nunca ha cambiado: null"
    assert_nil body["username_changeable_at"], "se puede cambiar ya: null"
  end

  test "user_json exposes the next change date when a username change happened" do
    @user.update!(username_changed_at: 5.days.ago)

    get user_url(@user), headers: @headers, as: :json
    body = JSON.parse(response.body)

    assert body["username_changed_at"].present?
    assert body["username_changeable_at"].present?
    assert_operator body["username_changeable_at"], :>, body["username_changed_at"]
  end

  # --- PATCH /users/:id endurecido ---
  test "a user cannot change their own password through PATCH /users/:id" do
    patch user_url(@user), params: { user: { password: "nuevaclave", password_confirmation: "nuevaclave" } }, headers: @headers, as: :json
    assert_response :forbidden
    assert @user.reload.authenticate("password123")
  end

  test "a user cannot change their own email through PATCH /users/:id" do
    patch user_url(@user), params: { user: { email: "nuevo@example.com" } }, headers: @headers, as: :json
    assert_response :forbidden
    assert_not_equal "nuevo@example.com", @user.reload.email
  end

  test "a user cannot change their own username through PATCH /users/:id" do
    patch user_url(@user), params: { user: { username: "otro_nombre" } }, headers: @headers, as: :json
    assert_response :forbidden
    assert_not_equal "otro_nombre", @user.reload.username
  end

  test "a user can still change their own name and preferences through PATCH /users/:id" do
    patch user_url(@user), params: { user: { name: "Nuevo Nombre", preferences: { theme: "dark" } } }, headers: @headers, as: :json
    assert_response :success
    assert_equal "Nuevo Nombre", @user.reload.name
    assert_equal "dark", @user.preferences_hash["theme"]
  end

  test "an admin can still edit another user's email" do
    admin = users(:admin)

    patch user_url(@user), params: { user: { email: "editado@example.com" } }, headers: admin_auth_headers(admin), as: :json
    assert_response :success
    assert_equal "editado@example.com", @user.reload.email
  end

  # --- admin editandose a si mismo: mismo bloqueo que cualquier usuario ---

  test "an admin cannot change their own password/email/username through PATCH /users/:id" do
    admin = users(:admin)
    headers = admin_auth_headers(admin)
    original_email = admin.email
    original_username = admin.username

    patch user_url(admin), params: { user: { password: "nuevaclave", password_confirmation: "nuevaclave" } }, headers: headers, as: :json
    assert_response :forbidden
    patch user_url(admin), params: { user: { email: "admin-nuevo@example.com" } }, headers: headers, as: :json
    assert_response :forbidden
    patch user_url(admin), params: { user: { username: "admin_nuevo" } }, headers: headers, as: :json
    assert_response :forbidden

    admin.reload
    assert_not admin.authenticate("nuevaclave"), "la contrasena del admin no debe cambiar"
    assert_equal original_email, admin.email
    assert_equal original_username, admin.username
  end

  # --- validaciones de tipo / longitud en bytes / cooldown ---
  test "password rejects non-string values" do
    [ 123456, [ "password123" ], { "password" => "password123" } ].each do |bad|
      post me_password_users_url, params: { current_password: "password123", password: bad, password_confirmation: bad }, headers: @headers, as: :json
      assert_response :unprocessable_content
      body = JSON.parse(response.body)
      assert_equal "validation_failed", body["error_code"]
      assert_equal({ "password" => "password_invalid", "password_confirmation" => "password_invalid" }, body["field_errors"])
    end

    [ 123456, [ "password123" ], "password123\0" ].each do |bad_confirmation|
      post me_password_users_url, params: { current_password: "password123", password: "nuevaclave", password_confirmation: bad_confirmation }, headers: @headers, as: :json
      assert_response :unprocessable_content
      body = JSON.parse(response.body)
      assert_equal "validation_failed", body["error_code"]
      assert_equal({ "password_confirmation" => "password_invalid" }, body["field_errors"])
    end
    assert @user.reload.authenticate("password123")
  end

  test "password over 72 bytes is rejected before hashing" do
    long = "a" * 73
    post me_password_users_url, params: { current_password: "password123", password: long, password_confirmation: long }, headers: @headers, as: :json
    assert_response :unprocessable_content
    body = JSON.parse(response.body)
    assert_equal "validation_failed", body["error_code"]
    assert_equal({ "password" => "password_too_long" }, body["field_errors"])
    assert @user.reload.authenticate("password123")
  end
  test "password without confirmation is 422" do
    post me_password_users_url, params: { current_password: "password123", password: "nuevaclave" }, headers: @headers, as: :json
    assert_response :unprocessable_content
    assert @user.reload.authenticate("password123")
  end
  test "submitting the same username does not consume the 30-day cooldown" do
    patch me_username_users_url, params: { username: @user.username }, headers: @headers, as: :json
    assert_response :success
    assert_nil @user.reload.username_changed_at
  end
  test "password params are filtered from the log with fake values" do
    fake_old = "fake-old-#{SecureRandom.hex(4)}"
    fake_new = "fake-new-#{SecureRandom.hex(4)}"
    # La config de Rails ya compilo :passw a un regex; probamos el filtrador real.
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    result = filter.filter(current_password: fake_old, password: fake_new, password_confirmation: fake_new)
    payload = result.to_s
    refute_includes payload, fake_old
    refute_includes payload, fake_new
  end

  # --- PR #204 fix forward ---
  test "same username (including casing variants) returns 200 with a full body and keeps dates" do
    set_at = 5.days.ago.change(usec: 0)
    @user.update!(username_changed_at: set_at)

    [ @user.username, @user.username.upcase, @user.username.capitalize ].each do |variant|
      patch me_username_users_url, params: { username: variant }, headers: @headers, as: :json
      assert_response :success
      body = JSON.parse(response.body)
      assert_equal @user.username, body["username"]
      assert_equal set_at.utc.iso8601, Time.parse(body["username_changed_at"]).utc.iso8601
      assert_equal (set_at + User::USERNAME_CHANGE_COOLDOWN).utc.iso8601,
                   Time.parse(body["username_changeable_at"]).utc.iso8601
      assert_equal set_at.to_i, @user.reload.username_changed_at.to_i, "no debe consumir cooldown"
    end
  end

  test "password with NUL bytes is 422 (no 500 from bcrypt)" do
    post me_password_users_url,
         params: { current_password: "password123", password: "abc\0def", password_confirmation: "abc\0def" },
         headers: @headers, as: :json
    assert_response :unprocessable_content
    assert @user.reload.authenticate("password123")
  end

  test "non-string current_password is 422" do
    post me_password_users_url,
         params: { current_password: [ "password123" ], password: "nuevaclave", password_confirmation: "nuevaclave" },
         headers: @headers, as: :json
    assert_response :unprocessable_content
    assert @user.reload.authenticate("password123")
  end

  test "UTF-8 password over 72 bytes is 422" do
    long = "á" * 37 # 74 bytes en UTF-8
    assert_operator long.bytesize, :>, 72
    post me_password_users_url,
         params: { current_password: "password123", password: long, password_confirmation: long },
         headers: @headers, as: :json
    assert_response :unprocessable_content
    assert @user.reload.authenticate("password123")
  end
end
