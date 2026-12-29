require "test_helper"

# Endpoints de administracion de especialistas, ocultos tras el flag OFF.
class V2AdminSpecialistsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :categories

  setup do
    @previous_flag = ENV["FEATURE_SPECIALISTS"]
    ENV["FEATURE_SPECIALISTS"] = "true"
    @admin = users(:admin)
    @admin_headers = admin_auth_headers(@admin)
    @player = users(:player_one)
    @player_headers = player_auth_headers(@player)
    @application = SpecialistApplication.create!(user: @player, cedula: "12345678")
  end

  teardown do
    ENV["FEATURE_SPECIALISTS"] = @previous_flag
    FeatureFlags.reset!
  end

  test "all endpoints respond neutral 404 when the flag is OFF" do
    ENV["FEATURE_SPECIALISTS"] = "false"

    [ [ :get, "/v2/admin/specialists/invitations" ],
      [ :post, "/v2/admin/specialists/invitations" ],
      [ :get, "/v2/admin/specialists/applications" ],
      [ :get, "/v2/admin/specialists/applications/#{@application.id}" ],
      [ :post, "/v2/admin/specialists/applications/#{@application.id}/approve" ],
      [ :post, "/v2/admin/specialists/applications/#{@application.id}/reject" ],
      [ :post, "/v2/admin/specialists/applications/#{@application.id}/revoke" ] ].each do |method, path|
      public_send(method, path, headers: @admin_headers)
      assert_response :not_found, "#{method.upcase} #{path}"
      assert_equal "record_not_found", json_response["error_code"]
    end
  end

  test "admin only" do
    get "/v2/admin/specialists/applications", headers: @player_headers
    assert_response :forbidden

    get "/v2/admin/specialists/applications"
    assert_response :not_found
    assert_equal "record_not_found", json_response["error_code"]
  end

  test "creates an invitation returning the token once and lists without digests" do
    post "/v2/admin/specialists/invitations", headers: @admin_headers
    assert_response :created
    token = json_response["token"]
    invitation_id = json_response["id"]
    assert token.present?
    assert_equal SpecialistInvitationToken.digest(token), SpecialistInvitation.find(invitation_id).token_digest

    get "/v2/admin/specialists/invitations", headers: @admin_headers
    assert_response :success
    row = json_response["invitations"].first
    assert_equal invitation_id, row["id"]
    assert_not row.key?("token")
    assert_not row.key?("token_digest")
    assert_not_includes response.body, token
  end

  test "lists and shows applications without exposing the encrypted cedula" do
    get "/v2/admin/specialists/applications", headers: @admin_headers
    assert_response :success
    row = json_response["applications"].first
    assert_equal @application.id, row["id"]
    assert_equal true, row["cedula_present"]
    assert_not row.key?("cedula")
    assert_not row.key?("ciphertext_cedula")
    assert_not_includes response.body, "12345678"

    get "/v2/admin/specialists/applications/#{@application.id}", headers: @admin_headers
    assert_response :success
    assert_equal @application.id, json_response["application"]["id"]
    assert_not_includes response.body, "12345678"
  end

  test "rejects an invalid status filter" do
    get "/v2/admin/specialists/applications?status=inexistente", headers: @admin_headers
    assert_response :bad_request
  end

  test "approve audits the decision and promotes the user" do
    @player.create_specialist_profile!(specialty: "Cardiología", bio: "Bio", is_verified: false)

    post "/v2/admin/specialists/applications/#{@application.id}/approve", headers: @admin_headers
    assert_response :success
    @application.reload
    assert_equal "approved", @application.status
    assert_equal @admin, @application.reviewer
    assert_not_nil @application.reviewed_at
    assert_equal @admin.id, @application.approved_by_id
    assert_not_nil @application.approved_at
    assert_equal "specialist", @player.reload.role
    assert_equal true, @player.specialist_profile.is_verified

    post "/v2/admin/specialists/applications/#{@application.id}/approve", headers: @admin_headers
    assert_response :not_found
  end

  test "approve without a profile promotes the role but does not publish a specialist surface" do
    post "/v2/admin/specialists/applications/#{@application.id}/approve", headers: @admin_headers
    assert_response :success
    assert_equal "specialist", @player.reload.role
    assert_nil @player.specialist_profile

    get "/specialists", headers: player_auth_headers(@player)
    assert_response :success
    assert_not_includes JSON.parse(response.body).map { |row| row["id"] }, @player.id
  end

  test "database and controller allow a single approved application per user" do
    post "/v2/admin/specialists/applications/#{@application.id}/approve", headers: @admin_headers
    assert_response :success

    second = SpecialistApplication.create!(user: @player, cedula: "87654321", status: :rejected,
                                           rejection_reason: "Previa")
    second.update_column(:status, :pending)
    post "/v2/admin/specialists/applications/#{second.id}/approve", headers: @admin_headers
    assert_response :conflict

    assert_raises(ActiveRecord::RecordNotUnique) do
      SpecialistApplication.insert_all!([
        { user_id: @player.id, status: 1, ciphertext_cedula: "otra",
          created_at: Time.current, updated_at: Time.current }
      ])
    end
  end

  test "approve conflicts without writes when the applicant became an admin" do
    @player.update!(role: :admin)

    post "/v2/admin/specialists/applications/#{@application.id}/approve", headers: @admin_headers
    assert_response :conflict
    @application.reload
    assert_equal "pending", @application.status
    assert_nil @application.reviewer
    assert_nil @application.approved_by_id
    assert_equal "admin", @player.reload.role
  end

  test "reject requires a reason and records audit" do
    post "/v2/admin/specialists/applications/#{@application.id}/reject", headers: @admin_headers
    assert_response :unprocessable_content

    post "/v2/admin/specialists/applications/#{@application.id}/reject",
         params: { rejection_reason: "  Documento incompleto  " }, headers: @admin_headers
    assert_response :success
    @application.reload
    assert_equal "rejected", @application.status
    assert_equal "Documento incompleto", @application.rejection_reason
    assert_equal @admin, @application.reviewer
    assert_not_nil @application.reviewed_at
  end

  test "revoke an approved application reverts role and preserves approval audit" do
    reviewer = User.create!(name: "Admin Revocador", email: "reviewer2@example.com",
                            username: "reviewer2", password: "password123", role: :admin)
    @player.create_specialist_profile!(specialty: "Cardiología", bio: "Bio", is_verified: true)
    @application.update!(status: :approved, reviewer: @admin, reviewed_at: 1.day.ago,
                         approved_by_id: @admin.id, approved_at: 1.day.ago)
    @player.update!(role: :specialist)

    post "/v2/admin/specialists/applications/#{@application.id}/revoke",
         headers: admin_auth_headers(reviewer)
    assert_response :success
    @application.reload
    assert_equal "revoked", @application.status
    assert_equal reviewer, @application.reviewer
    assert_not_nil @application.reviewed_at
    assert_equal @admin.id, @application.approved_by_id
    assert_not_nil @application.approved_at
    assert_equal "player", @player.reload.role
    assert_equal false, @player.specialist_profile.is_verified
  end
end
