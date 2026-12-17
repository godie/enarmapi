require "test_helper"

class SpecialistsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  # Lista blanca exacta que los endpoints publicos de especialistas deben
  # devolver: cualquier clave fuera de aqui rompe estos tests a proposito.
  ALLOWED_SPECIALIST_KEYS = %w[id name username avatar specialist_profile].freeze
  ALLOWED_PROFILE_KEYS = %w[bio specialty is_verified enarm_score].freeze

  setup do
    @user = users(:user_one)
    @auth_headers = admin_auth_headers(@user)
    # Especialista con todas las columnas pobladas, para verificar que la
    # serializacion se limita a la lista blanca.
    @specialist_user = User.create!(
      name: "Dr. Specialist",
      email: "specialist@example.com",
      username: "specialist_doc",
      password: "password",
      password_confirmation: "password",
      google_id: "google-#{SecureRandom.hex(6)}",
      facebook_id: "fb-#{SecureRandom.hex(6)}",
      role: :specialist
    )
    @specialist_user.create_specialist_profile!(
      specialty: "Cardiología", is_verified: true, bio: "Expert", enarm_score: 95
    )
  end

  test "should get index when authenticated" do
    get specialists_url, headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
  end

  test "should get unauthorized on index without token" do
    get specialists_url, as: :json
    assert_response :unauthorized
  end

  test "should get show when authenticated" do
    get specialist_url(@specialist_user), headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal @specialist_user.id, json["id"]
    assert json["specialist_profile"].present?
    assert_equal "Cardiología", json["specialist_profile"]["specialty"]
  end

  test "should return not_found for show with invalid id" do
    get specialist_url(999999), headers: @auth_headers, as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "Specialist not found", json["error"]
  end

  # --- Lista blanca: la respuesta se limita a los campos publicos ---
  test "show returns exactly the whitelisted keys" do
    get specialist_url(@specialist_user), headers: @auth_headers, as: :json
    json = JSON.parse(response.body)

    assert_equal ALLOWED_SPECIALIST_KEYS.sort, json.keys.sort,
                 "show no debe devolver claves fuera de la lista blanca"
    assert_equal ALLOWED_PROFILE_KEYS.sort, json["specialist_profile"].keys.sort,
                 "specialist_profile debe limitarse a la lista blanca"
  end

  test "index returns exactly the whitelisted keys" do
    get specialists_url, headers: @auth_headers, as: :json
    json = JSON.parse(response.body)

    assert_not_empty json
    json.each do |row|
      assert_equal ALLOWED_SPECIALIST_KEYS.sort, row.keys.sort
      assert_equal ALLOWED_PROFILE_KEYS.sort, row["specialist_profile"].keys.sort
    end
  end

  test "response contains only the whitelisted subset for a fully populated user" do
    get specialist_url(@specialist_user), headers: @auth_headers, as: :json
    body = JSON.parse(response.body)
    raw = response.body

    (body.keys - ALLOWED_SPECIALIST_KEYS).each do |extra|
      flunk "show devolvio una clave fuera de la lista blanca: #{extra}"
    end
    assert_not_includes raw, @specialist_user.password_digest
    assert_not_includes raw, @specialist_user.google_id
    assert_not_includes raw, @specialist_user.email
  end
end
