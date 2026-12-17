require "test_helper"

class SpecialistsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  ALLOWED_SPECIALIST_KEYS = %w[id name username avatar specialist_profile].freeze
  ALLOWED_PROFILE_KEYS = %w[bio specialty is_verified enarm_score].freeze

  setup do
    @admin = users(:admin)
    @admin_headers = admin_auth_headers(@admin)
    @user = users(:user_one)
    @auth_headers = admin_auth_headers(@user)
    @specialist_user = User.create!(
      name: "Dr. Specialist",
      email: "specialist@example.com",
      username: "specialist_doc",
      password: "password",
      password_confirmation: "password",
      google_id: "google-specialist-123",
      facebook_id: "facebook-specialist-123",
      preferences: { "avatar" => "https://cdn.example.com/a.png", "theme" => "dark" },
      role: :specialist
    )
    @specialist_user.create_specialist_profile!(
      specialty: "Cardiología",
      is_verified: true,
      bio: "Expert",
      enarm_score: 85
    )
  end

  test "should get index when authenticated" do
    unverified_specialist = create_specialist(verified: false)

    get specialists_url, headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json

    ids = json.map { |item| item["id"] }
    assert_includes ids, @specialist_user.id
    assert_not_includes ids, unverified_specialist.id

    specialist = json.find { |item| item["id"] == @specialist_user.id }
    assert_not_nil specialist
    assert_equal ALLOWED_SPECIALIST_KEYS.sort, specialist.keys.sort
    assert_equal "https://cdn.example.com/a.png", specialist["avatar"]
    %w[password_digest email google_id facebook_id preferences role].each do |field|
      assert_not specialist.key?(field), "Expected index response to omit #{field}"
    end

    profile = specialist["specialist_profile"]
    assert_equal ALLOWED_PROFILE_KEYS.sort, profile.keys.sort
    assert_equal "Cardiología", profile["specialty"]
    assert_equal "Expert", profile["bio"]
    assert_equal 85, profile["enarm_score"]
    assert_equal true, profile["is_verified"]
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
    assert_equal ALLOWED_SPECIALIST_KEYS.sort, json.keys.sort
    assert_equal "https://cdn.example.com/a.png", json["avatar"]
    %w[password_digest email google_id facebook_id preferences role].each do |field|
      assert_not json.key?(field), "Expected show response to omit #{field}"
    end
    assert_not_includes response.body, @specialist_user.password_digest
    assert_not_includes response.body, @specialist_user.google_id
    assert_not_includes response.body, @specialist_user.email

    assert json["specialist_profile"].present?
    assert_equal ALLOWED_PROFILE_KEYS.sort, json["specialist_profile"].keys.sort
    assert_equal "Cardiología", json["specialist_profile"]["specialty"]
    assert_equal "Expert", json["specialist_profile"]["bio"]
    assert_equal 85, json["specialist_profile"]["enarm_score"]
    assert_equal true, json["specialist_profile"]["is_verified"]
  end

  test "should return not_found for show when specialist is unverified for regular user" do
    unverified_specialist = create_specialist(verified: false)

    get specialist_url(unverified_specialist), headers: @auth_headers, as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "Specialist not found", json["error"]
  end

  test "should allow admin to view unverified specialist" do
    unverified_specialist = create_specialist(verified: false)

    get specialist_url(unverified_specialist), headers: @admin_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal unverified_specialist.id, json["id"]
    assert_equal ALLOWED_SPECIALIST_KEYS.sort, json.keys.sort
    assert_equal ALLOWED_PROFILE_KEYS.sort, json["specialist_profile"].keys.sort
  end

  test "should allow specialist to view their own unverified profile" do
    unverified_specialist = create_specialist(verified: false)

    get specialist_url(unverified_specialist), headers: admin_auth_headers(unverified_specialist), as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal unverified_specialist.id, json["id"]
    assert_equal ALLOWED_SPECIALIST_KEYS.sort, json.keys.sort
    assert_equal ALLOWED_PROFILE_KEYS.sort, json["specialist_profile"].keys.sort
  end

  test "should return not_found for show when specialist has no profile for regular user" do
    specialist_without_profile = create_specialist_without_profile

    get specialist_url(specialist_without_profile), headers: @auth_headers, as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "Specialist not found", json["error"]
  end

  test "should allow admin and owner to view specialist without profile" do
    specialist_without_profile = create_specialist_without_profile

    get specialist_url(specialist_without_profile), headers: @admin_headers, as: :json
    assert_response :success
    admin_json = JSON.parse(response.body)
    assert_equal specialist_without_profile.id, admin_json["id"]
    assert_nil admin_json["specialist_profile"]

    get specialist_url(specialist_without_profile), headers: admin_auth_headers(specialist_without_profile), as: :json
    assert_response :success
    owner_json = JSON.parse(response.body)
    assert_equal specialist_without_profile.id, owner_json["id"]
    assert_nil owner_json["specialist_profile"]
  end

  test "should return nil avatar when legacy preference is structured" do
    @specialist_user.update!(preferences: { "avatar" => { "url" => "x", "secret" => "no" } })

    get specialist_url(@specialist_user), headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_nil json["avatar"]
    assert_not_includes response.body, "secret"
  end

  test "should return nil avatar when avatar preference is absent without leaking other preferences" do
    @specialist_user.update!(preferences: { "theme" => "dark", "sentinel" => "zzz" })

    get specialist_url(@specialist_user), headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_nil json["avatar"]
    assert_not_includes response.body, "sentinel"
    assert_not_includes response.body, "zzz"
  end

  test "should return not_found for show when user is not a specialist" do
    get specialist_url(@user), headers: @auth_headers, as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "Specialist not found", json["error"]
  end

  test "should return not_found for show with invalid id" do
    get specialist_url(999999), headers: @auth_headers, as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "Specialist not found", json["error"]
  end

  private

  def create_specialist(verified:)
    user = create_specialist_without_profile
    user.create_specialist_profile!(
      specialty: "Pediatría",
      is_verified: verified,
      bio: "Pending verification"
    )
    user
  end

  def create_specialist_without_profile
    User.create!(
      name: "Dr. #{SecureRandom.hex(3)}",
      email: "sp-#{SecureRandom.hex(4)}@example.com",
      username: "sp_#{SecureRandom.hex(4)}",
      password: "password",
      password_confirmation: "password",
      role: :specialist
    )
  end
end
