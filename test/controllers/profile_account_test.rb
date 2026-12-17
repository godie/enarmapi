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
    assert @user.reload.authenticate("password123"), "la contrasena no debe cambiar"
  end

  test "change password with a too short password is 422" do
    post me_password_users_url, params: { current_password: "password123", password: "corta", password_confirmation: "corta" }, headers: @headers, as: :json
    assert_response :unprocessable_entity
    assert @user.reload.authenticate("password123")
  end

  test "change password with a mismatched confirmation is 422" do
    post me_password_users_url, params: { current_password: "password123", password: "nuevaclave", password_confirmation: "otra" }, headers: @headers, as: :json
    assert_response :unprocessable_entity
    assert @user.reload.authenticate("password123")
  end

  test "change password with the same password is 422" do
    post me_password_users_url, params: { current_password: "password123", password: "password123", password_confirmation: "password123" }, headers: @headers, as: :json
    assert_response :unprocessable_entity
  end

  test "change password succeeds and does not return the token" do
    post me_password_users_url, params: { current_password: "password123", password: "nuevaclave", password_confirmation: "nuevaclave" }, headers: @headers, as: :json
    assert_response :success

    body = JSON.parse(response.body)
    assert_not body.key?("token")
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
    assert_response :unprocessable_entity

    body = JSON.parse(response.body)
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
    patch me_username_users_url, params: { username: "a" }, headers: @headers, as: :json
    assert_response :unprocessable_entity

    patch me_username_users_url, params: { username: "con espacios" }, headers: @headers, as: :json
    assert_response :unprocessable_entity

    patch me_username_users_url, params: { username: "mal@caracter" }, headers: @headers, as: :json
    assert_response :unprocessable_entity
  end

  test "username change to one already taken (different case) is 422" do
    User.create!(email: "tomado-#{SecureRandom.hex(3)}@example.com", username: "Username_Tomado", password: "password123")

    patch me_username_users_url, params: { username: "username_tomado" }, headers: @headers, as: :json
    assert_response :unprocessable_entity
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
end
