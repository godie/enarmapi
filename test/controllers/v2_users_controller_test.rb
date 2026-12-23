require "test_helper"

class V2UsersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email: "profile@example.com", password: "password123", username: "profiledoc")
    @token = JsonWebToken.encode(user_id: @user.id)
    @headers = { "Authorization" => "Bearer #{@token}" }
  end

  test "public profile returns stats and achievements" do
    get "/v2/users/#{@user.id}/public-profile", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal @user.id, json["id"]
    assert_equal "profiledoc", json["nickname"]
    assert json.key?("stats")
    assert json.key?("achievements")
    assert_equal 0, json["stats"]["totalPoints"]
    assert_equal 0, json["stats"]["accuracy"]
  end

  test "public profile includes achievements once unlocked" do
    achievement = Achievement.create!(name: "Puntos", description: "d", criteria: { "any" => true }, points: 30)
    UserAchievement.create!(user: @user, achievement: achievement, progress: { "p" => 1 })

    get "/v2/users/#{@user.id}/public-profile", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 30, json["stats"]["totalPoints"]
    assert_equal 1, json["achievements"].size
    assert_equal "Puntos", json["achievements"].first["name"]
    assert_equal true, json["verified"]
  end

  test "public profile tolerates preferences stored as a JSON string" do
    @user.update_column(:preferences, '{"specialty":"Cardiología","avatar":"pic.png"}')

    get "/v2/users/#{@user.id}/public-profile", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal "Cardiología", json["specialty"]
    assert_equal "pic.png", json["avatar"]
  end

  test "public profile tolerates preferences stored as a non-hash scalar" do
    @user.update_column(:preferences, "no-json-at-all")

    get "/v2/users/#{@user.id}/public-profile", headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    assert_nil json["specialty"]
    assert_nil json["avatar"]
  end

  test "public profile requires authentication" do
    get "/v2/users/#{@user.id}/public-profile"
    assert_response :unauthorized
  end

  test "public profile returns 404 for unknown user" do
    get "/v2/users/999999/public-profile", headers: @headers
    assert_response :not_found
  end

  test "search requires authentication" do
    get "/v2/users/search", params: { q: "ana" }
    assert_response :unauthorized
  end

  test "search returns empty array when query is blank or shorter than 2 characters" do
    User.create!(email: "ana@example.com", password: "password123", name: "Dra. Ana", username: "ana_med")

    [ nil, "", " ", "a", " a " ].each do |short_query|
      get "/v2/users/search", params: { q: short_query }, headers: @headers
      assert_response :success
      assert_equal [], JSON.parse(response.body)
    end
  end

  test "search matches name and username, omits email and current user, and returns expected fields" do
    @user.update!(name: "Ana Propia", username: "ana_propia")
    peer_by_name = User.create!(
      email: "lopez@example.com",
      password: "password123",
      name: "Dra. Ana López",
      username: "dra_lopez",
      preferences: { "specialty" => "Medicina Interna", "avatar" => "medical_services" }
    )
    peer_by_username = User.create!(
      email: "morales@example.com",
      password: "password123",
      name: "Sofía Morales",
      username: "anasofia_r1",
      preferences: { "specialty" => "Pediatría" }
    )
    User.create!(
      email: "carlos@example.com",
      password: "password123",
      name: "Dr. Carlos Méndez",
      username: "carlos_med"
    )

    get "/v2/users/search", params: { q: "ana" }, headers: @headers
    assert_response :success

    json = JSON.parse(response.body)
    ids = json.map { |entry| entry["id"] }
    assert_includes ids, peer_by_name.id
    assert_includes ids, peer_by_username.id
    assert_not_includes ids, @user.id
    assert_equal 2, json.length

    ana_entry = json.find { |entry| entry["id"] == peer_by_name.id }
    assert_equal %w[avatar id name specialty username], ana_entry.keys.sort
    assert_equal "Dra. Ana López", ana_entry["name"]
    assert_equal "dra_lopez", ana_entry["username"]
    assert_equal "Medicina Interna", ana_entry["specialty"]
    assert_equal "medical_services", ana_entry["avatar"]
    json.each do |entry|
      assert_not entry.key?("email"), "GET /v2/users/search must not expose email"
      assert_not entry.key?("password_digest"), "GET /v2/users/search must not expose password_digest"
    end
  end

  test "search never matches emails (partial or exact)" do
    User.create!(
      email: "exact.peer@example.com",
      password: "password123",
      name: "Dr. Roberto Ruiz",
      username: "r_ruiz"
    )

    [ "exact.peer@exam", "EXACT.PEER@EXAMPLE.COM", "example.com" ].each do |query|
      get "/v2/users/search", params: { q: query }, headers: @headers
      assert_response :success, "query #{query}"
      assert_equal [], JSON.parse(response.body), "query #{query} no debe confirmar correos"
    end
  end

  test "search escapes SQL LIKE wildcards" do
    User.create!(email: "normal@example.com", password: "password123", name: "Dr. Normal", username: "dr_normal")
    literal_match = User.create!(email: "pct@example.com", password: "password123", name: "100% ENARM", username: "pct_user")

    get "/v2/users/search", params: { q: "%%" }, headers: @headers
    assert_response :success
    assert_equal [], JSON.parse(response.body)

    get "/v2/users/search", params: { q: "100%" }, headers: @headers
    assert_response :success
    assert_equal [ literal_match.id ], JSON.parse(response.body).map { |entry| entry["id"] }
  end

  test "search caps results at 10 users" do
    12.times do |i|
      User.create!(
        email: "med#{i}@example.com",
        password: "password123",
        name: "Medico #{i}",
        username: "medico_#{i}"
      )
    end

    get "/v2/users/search", params: { q: "Medico" }, headers: @headers
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal 10, json.length
  end

  test "search is rate limited per user and per IP" do
    store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = store

    ip_headers = { "REMOTE_ADDR" => "203.0.113.10" }
    V2UsersController::SEARCH_RATE_LIMIT_USER.times do
      get "/v2/users/search", params: { q: "ana" }, headers: @headers.merge(ip_headers)
      assert_response :success
    end
    get "/v2/users/search", params: { q: "ana" }, headers: @headers.merge(ip_headers)
    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]

    # Otro usuario detras de la misma IP conserva su propio bucket de usuario.
    peer = User.create!(email: "search-peer@example.com", password: "password123", username: "search_peer")
    peer_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: peer.id)}" }.merge(ip_headers)
    V2UsersController::SEARCH_RATE_LIMIT_USER.times do
      get "/v2/users/search", params: { q: "ana" }, headers: peer_headers
      assert_response :success
    end
    # Tope por IP alcanzado: un tercer usuario en la misma IP queda limitado.
    third = User.create!(email: "search-third@example.com", password: "password123", username: "search_third")
    third_headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: third.id)}" }.merge(ip_headers)
    get "/v2/users/search", params: { q: "ana" }, headers: third_headers
    assert_response :too_many_requests

    # El mismo tercer usuario desde otra IP si puede buscar.
    get "/v2/users/search", params: { q: "ana" },
        headers: third_headers.merge("REMOTE_ADDR" => "203.0.113.11")
    assert_response :success
  ensure
    ApplicationController.rate_limit_store = nil
  end
end
