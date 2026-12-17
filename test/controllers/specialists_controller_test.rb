require "test_helper"

class SpecialistsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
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
      preferences: { "theme" => "dark" },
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
    get specialists_url, headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json

    specialist = json.find { |item| item["id"] == @specialist_user.id }
    assert_not_nil specialist
    assert_equal %w[id name role specialist_profile username], specialist.keys.sort
    %w[password_digest email google_id facebook_id preferences].each do |field|
      assert_not specialist.key?(field), "Expected index response to omit #{field}"
    end

    profile = specialist["specialist_profile"]
    assert_equal %w[bio enarm_score id is_verified specialty], profile.keys.sort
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
    assert_equal %w[id name role specialist_profile username], json.keys.sort
    %w[password_digest email google_id facebook_id preferences].each do |field|
      assert_not json.key?(field), "Expected show response to omit #{field}"
    end

    assert json["specialist_profile"].present?
    assert_equal %w[bio enarm_score id is_verified specialty], json["specialist_profile"].keys.sort
    assert_equal "Cardiología", json["specialist_profile"]["specialty"]
    assert_equal "Expert", json["specialist_profile"]["bio"]
    assert_equal 85, json["specialist_profile"]["enarm_score"]
    assert_equal true, json["specialist_profile"]["is_verified"]
  end

  test "should return not_found for show when specialist is unverified" do
    unverified_specialist = User.create!(
      name: "Dr. Unverified",
      email: "unverified_specialist@example.com",
      username: "unverified_doc",
      password: "password",
      password_confirmation: "password",
      role: :specialist
    )
    unverified_specialist.create_specialist_profile!(
      specialty: "Pediatría",
      is_verified: false,
      bio: "Pending verification"
    )

    get specialist_url(unverified_specialist), headers: @auth_headers, as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "Specialist not found", json["error"]
  end

  test "should return not_found for show when specialist has no profile" do
    specialist_without_profile = User.create!(
      name: "Dr. No Profile",
      email: "noprofile_specialist@example.com",
      username: "noprofile_doc",
      password: "password",
      password_confirmation: "password",
      role: :specialist
    )

    get specialist_url(specialist_without_profile), headers: @auth_headers, as: :json
    assert_response :not_found
    json = JSON.parse(response.body)
    assert_equal "Specialist not found", json["error"]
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
end
