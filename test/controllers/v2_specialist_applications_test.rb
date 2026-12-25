require "test_helper"

# Flujo del jugador para invitaciones y solicitudes de especialistas.
class V2SpecialistApplicationsTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @previous_flag = ENV["FEATURE_SPECIALISTS"]
    ENV["FEATURE_SPECIALISTS"] = "true"
    @admin = users(:admin)
    @user = users(:player_one)
    @headers = player_auth_headers(@user)
    @token, @invitation = SpecialistInvitationToken.issue(created_by: @admin)
  end

  teardown do
    ENV["FEATURE_SPECIALISTS"] = @previous_flag
    FeatureFlags.reset!
  end

  test "endpoints respond neutral 404 when the flag is OFF or the caller is anonymous" do
    ENV["FEATURE_SPECIALISTS"] = "false"

    post "/v2/specialists/invitations/accept",
         params: { token: @token, cedula: "12345678" }, headers: @headers
    assert_response :not_found
    assert_equal "record_not_found", json_response["error_code"]

    get "/v2/specialists/applications/me", headers: @headers
    assert_response :not_found

    ENV["FEATURE_SPECIALISTS"] = "true"
    post "/v2/specialists/invitations/accept", params: { token: @token, cedula: "12345678" }
    assert_response :not_found
    assert @invitation.reload.used_at.nil?
  end

  test "accept creates a pending application, consumes the token once and encrypts the cedula" do
    post "/v2/specialists/invitations/accept",
         params: { token: @token, cedula: " 12345678 " }, headers: @headers
    assert_response :created
    application = SpecialistApplication.find(json_response["application"]["id"])
    assert_equal "pending", application.status
    assert_equal @user, application.user
    assert_equal @invitation, application.invitation
    assert_equal "12345678", application.cedula
    assert_not_includes application.ciphertext_cedula, "12345678"
    assert_not_includes response.body, "12345678"
    assert_not_nil @invitation.reload.used_at

    post "/v2/specialists/invitations/accept",
         params: { token: @token, cedula: "87654321" }, headers: @headers
    assert_response :not_found
  end

  test "rejects invalid or expired invitations" do
    [ "inexistente", nil ].each do |bad_token|
      post "/v2/specialists/invitations/accept",
           params: { token: bad_token, cedula: "12345678" }, headers: @headers
      assert_response :not_found
    end

    expired_token, = SpecialistInvitationToken.issue(created_by: @admin, expires_in: -1.minute)
    post "/v2/specialists/invitations/accept",
         params: { token: expired_token, cedula: "12345678" }, headers: @headers
    assert_response :not_found
  end

  test "invalid application does not consume the invitation" do
    post "/v2/specialists/invitations/accept", params: { token: @token }, headers: @headers
    assert_response :unprocessable_content
    assert_nil @invitation.reload.used_at

    SpecialistApplication.create!(user: @user, cedula: "12345678")
    post "/v2/specialists/invitations/accept",
         params: { token: @token, cedula: "87654321" }, headers: @headers
    assert_response :unprocessable_content
    assert_nil @invitation.reload.used_at
  end

  test "my_application returns only the user's status without sensitive data" do
    get "/v2/specialists/applications/me", headers: @headers
    assert_response :success
    assert_nil json_response["application"]

    post "/v2/specialists/invitations/accept",
         params: { token: @token, cedula: "12345678" }, headers: @headers
    assert_response :created

    get "/v2/specialists/applications/me", headers: @headers
    assert_response :success
    row = json_response["application"]
    assert_equal "pending", row["status"]
    assert_not row.key?("cedula")
    assert_not row.key?("ciphertext_cedula")
    assert_not_includes response.body, "12345678"
  end

  test "cedula is filtered from request parameters even on rejected requests" do
    assert Rails.application.config.filter_parameters.any? { |f| f.to_s.include?("cedula") }

    post "/v2/specialists/invitations/accept",
         params: { token: "invalido", cedula: "12345678" }, headers: @headers
    assert_response :not_found
    assert_not_includes request.filtered_parameters.to_s, "12345678"
  end

  test "token and cedula are accepted only from the request body" do
    post "/v2/specialists/invitations/accept?token=#{@token}&cedula=12345678",
         params: {}.to_json, headers: @headers.merge("Content-Type" => "application/json")
    assert_response :not_found
    assert_nil @invitation.reload.used_at
  end

  test "invalid cedula types or format are rejected without consuming the invitation" do
    [ { "a" => "1" }, [ "12345678" ], "123", "abcdefgh" ].each do |bad_cedula|
      post "/v2/specialists/invitations/accept",
           params: { token: @token, cedula: bad_cedula }.to_json,
           headers: @headers.merge("Content-Type" => "application/json")
      assert_response :unprocessable_content
      assert_nil @invitation.reload.used_at
    end
  end

  test "preserves leading zeros in the cedula" do
    post "/v2/specialists/invitations/accept",
         params: { token: @token, cedula: "00123456" }.to_json,
         headers: @headers.merge("Content-Type" => "application/json")
    assert_response :created
    assert_equal "00123456", SpecialistApplication.find(json_response["application"]["id"]).cedula
  end

  test "database uniqueness conflict is reported as a business error without consuming the invitation" do
    SpecialistApplication.expects(:create!).raises(ActiveRecord::RecordNotUnique)

    post "/v2/specialists/invitations/accept",
         params: { token: @token, cedula: "12345678" }, headers: @headers
    assert_response :unprocessable_content
    assert_equal [ "Ya tienes una solicitud pendiente" ], json_response["errors"]
    assert_nil @invitation.reload.used_at
  end

  test "verified badge on public profile requires both the flag and a verified profile" do
    @user.create_specialist_profile!(specialty: "Cardiología", bio: "Bio", is_verified: true)
    ENV["FEATURE_SPECIALISTS"] = "false"

    get "/v2/users/#{@user.id}/public-profile", headers: @headers
    assert_response :success
    assert_not json_response.key?("specialistVerified")

    ENV["FEATURE_SPECIALISTS"] = "true"
    get "/v2/users/#{@user.id}/public-profile", headers: @headers
    assert_response :success
    assert_equal true, json_response["specialistVerified"]
  end
end
