require "test_helper"

class SpecialistsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  # Lista blanca exacta que los endpoints publicos de especialistas deben
  # devolver: cualquier clave fuera de aqui rompe estos tests a proposito.
  ALLOWED_SPECIALIST_KEYS = %w[id name username avatar specialist_profile].freeze
  ALLOWED_PROFILE_KEYS = %w[bio specialty is_verified enarm_score].freeze

  setup do
    @previous_override = ENV["FEATURE_SPECIALISTS"]
    ENV["FEATURE_SPECIALISTS"] = "true"
    @admin = users(:admin)
    @admin_headers = admin_auth_headers(@admin)
    @player = users(:user_one)
    @player_headers = admin_auth_headers(@player)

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
      preferences: { "avatar" => "https://cdn.example.com/a.png", "theme" => "dark" },
      role: :specialist
    )
    @specialist_user.create_specialist_profile!(
      specialty: "Cardiología", is_verified: true, bio: "Expert", enarm_score: 95
    )
  end

  teardown do
    ENV["FEATURE_SPECIALISTS"] = @previous_override
    FeatureFlags.reset!
  end

  test "should get index when authenticated" do
    get specialists_url, headers: @player_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
  end

  test "should hide index from anonymous callers with a neutral 404" do
    get specialists_url, as: :json
    assert_response :not_found
    assert_equal "record_not_found", JSON.parse(response.body)["error_code"]
  end

  test "should get show when authenticated" do
    get specialist_url(@specialist_user), headers: @player_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal @specialist_user.id, json["id"]
    assert json["specialist_profile"].present?
    assert_equal "Cardiología", json["specialist_profile"]["specialty"]
  end

  test "should return not_found for show with invalid id" do
    get specialist_url(999999), headers: @player_headers, as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "record_not_found", json["error_code"]
    assert_equal "No se encontró el especialista solicitado.", json["error"]
  end

  # --- Lista blanca: la respuesta se limita a los campos publicos ---
  test "show returns exactly the whitelisted keys" do
    get specialist_url(@specialist_user), headers: @player_headers, as: :json
    json = JSON.parse(response.body)

    assert_equal ALLOWED_SPECIALIST_KEYS.sort, json.keys.sort,
                 "show no debe devolver claves fuera de la lista blanca"
    assert_equal ALLOWED_PROFILE_KEYS.sort, json["specialist_profile"].keys.sort,
                 "specialist_profile debe limitarse a la lista blanca"
  end

  test "index returns exactly the whitelisted keys" do
    get specialists_url, headers: @player_headers, as: :json
    json = JSON.parse(response.body)

    assert_not_empty json
    json.each do |row|
      assert_equal ALLOWED_SPECIALIST_KEYS.sort, row.keys.sort
      assert_equal ALLOWED_PROFILE_KEYS.sort, row["specialist_profile"].keys.sort
    end
  end

  test "response contains only the whitelisted subset for a fully populated user" do
    get specialist_url(@specialist_user), headers: @player_headers, as: :json
    body = JSON.parse(response.body)
    raw = response.body

    (body.keys - ALLOWED_SPECIALIST_KEYS).each do |extra|
      flunk "show devolvio una clave fuera de la lista blanca: #{extra}"
    end
    assert_not_includes raw, @specialist_user.password_digest
    assert_not_includes raw, @specialist_user.google_id
    assert_not_includes raw, @specialist_user.email
  end

  # --- Visibilidad de un especialista NO verificado ---
  test "show hides an unverified specialist from a player" do
    unverified = create_specialist(verified: false)

    get specialist_url(unverified), headers: @player_headers, as: :json
    assert_response :not_found
  end

  test "show lets an admin see an unverified specialist" do
    unverified = create_specialist(verified: false)

    get specialist_url(unverified), headers: @admin_headers, as: :json
    assert_response :success
    assert_equal unverified.id, JSON.parse(response.body)["id"]
  end

  test "show lets the specialist see their own unverified profile" do
    unverified = create_specialist(verified: false)

    get specialist_url(unverified), headers: admin_auth_headers(unverified), as: :json
    assert_response :success
    assert_equal unverified.id, JSON.parse(response.body)["id"]
  end

  test "index only lists verified specialists" do
    unverified = create_specialist(verified: false)

    get specialists_url, headers: @player_headers, as: :json
    ids = JSON.parse(response.body).map { |s| s["id"] }
    assert_includes ids, @specialist_user.id
    assert_not_includes ids, unverified.id
  end

  # --- avatar: solo string (URL) o null ---
  test "avatar returns the string when it is a URL" do
    get specialist_url(@specialist_user), headers: @player_headers, as: :json
    assert_equal "https://cdn.example.com/a.png", JSON.parse(response.body)["avatar"]
  end

  test "avatar is null when the legacy preference is a structured value" do
    @specialist_user.update!(preferences: { "avatar" => { "url" => "x", "secret" => "no" } })

    get specialist_url(@specialist_user), headers: @player_headers, as: :json
    body = JSON.parse(response.body)

    assert_nil body["avatar"], "un avatar estructurado legado debe descartarse"
    assert_not_includes response.body, "secret"
  end

  test "avatar is null when there is no avatar preference and does not leak other preferences" do
    @specialist_user.update!(preferences: { "theme" => "dark", "sentinel" => "zzz" })

    get specialist_url(@specialist_user), headers: @player_headers, as: :json
    body = JSON.parse(response.body)

    assert_nil body["avatar"]
    assert_not_includes response.body, "sentinel"
    assert_not_includes response.body, "zzz"
  end

  private

  def create_specialist(verified:)
    user = User.create!(
      name: "Dr. #{SecureRandom.hex(3)}",
      email: "sp-#{SecureRandom.hex(4)}@example.com",
      username: "sp_#{SecureRandom.hex(4)}",
      password: "password",
      password_confirmation: "password",
      role: :specialist
    )
    user.create_specialist_profile!(specialty: "General", is_verified: verified, bio: "Bio")
    user
  end
end
