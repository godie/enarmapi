require "test_helper"

module Players
  class AchievementsControllerTest < ActionDispatch::IntegrationTest
    fixtures :users, :achievements, :user_achievements, :categories # Changed from players, player_achievements

    setup do
      @player = users(:player_one)
      assert_not_nil @player, "Fixture users(:player_one) not loaded."
      @other_player = users(:player_two)
      assert_not_nil @other_player, "Fixture users(:player_two) not loaded."
      @admin = users(:admin)
      assert_not_nil @admin, "Fixture users(:admin) not loaded."
      @achievement1 = achievements(:exams_completed_1)
      assert_not_nil @achievement1, "Fixture achievements(:exams_completed_1) not loaded."
      @achievement2 = achievements(:exams_completed_5)
      assert_not_nil @achievement2, "Fixture achievements(:exams_completed_5) not loaded."

      @player_headers = player_auth_headers(@player)
      @other_player_headers = player_auth_headers(@other_player)
      @admin_headers = admin_auth_headers(@admin)
    end

    test "should return 401 when unauthenticated on users achievements endpoint" do
      get user_achievements_url(user_id: @player.id), as: :json
      assert_response :unauthorized
    end

    test "should return 401 when unauthenticated on players achievements endpoint" do
      get player_achievements_url(player_id: @player.id), as: :json
      assert_response :unauthorized
    end

    test "should return 401 before database lookup when unauthenticated for nonexistent user" do
      get player_achievements_url(player_id: "non_existent_player_id"), as: :json
      assert_response :unauthorized
    end

    test "should return 403 when non-admin queries another user's achievements" do
      get user_achievements_url(user_id: @player.id), headers: @other_player_headers, as: :json
      assert_response :forbidden

      response_json = JSON.parse(response.body)
      assert_equal "No autorizado", response_json["error"]
    end

    test "should get index for authenticated player and list their achievements" do
      user_achievement = UserAchievement.find_by!(user_id: @player.id, achievement_id: @achievement1.id)

      get player_achievements_url(player_id: @player.id), headers: @player_headers, as: :json
      assert_response :success, "Response was not success. Body: #{response.body}"

      response_json = JSON.parse(response.body)
      assert_kind_of Array, response_json
      assert_equal 1, response_json.size

      ach_json = response_json.first
      assert_equal @achievement1.id, ach_json["id"]
      assert_equal @achievement1.name, ach_json["name"]
      assert_equal @achievement1.description, ach_json["description"]
      assert_equal @achievement1.icon_url, ach_json["icon_url"]
      assert_equal @achievement1.points, ach_json["points"]
      assert_equal user_achievement.achieved_at.as_json, ach_json["achieved_at"]
      assert_equal user_achievement.progress, ach_json["progress"]

      assert_not ach_json.key?("criteria")
      assert_not ach_json.key?("created_at")
      assert_not ach_json.key?("updated_at")
    end

    test "should return requested user's own achieved_at and progress when two users earned the same achievement" do
      player_ua = UserAchievement.find_by!(user_id: @player.id, achievement_id: @achievement1.id)
      player_ua.update!(
        achieved_at: Time.zone.parse("2025-01-10T12:00:00Z"),
        progress: { "status" => "completed", "exams" => 1 }
      )
      player_ua.reload

      UserAchievement.where(user: @other_player).destroy_all
      other_ua = UserAchievement.create!(
        user: @other_player,
        achievement: @achievement1,
        achieved_at: Time.zone.parse("2025-02-20T15:30:00Z"),
        progress: { "status" => "verified", "exams" => 3 }
      )
      other_ua.reload

      get user_achievements_url(user_id: @other_player.id), headers: @other_player_headers, as: :json
      assert_response :success, "Response was not success. Body: #{response.body}"

      other_response = JSON.parse(response.body)
      assert_equal 1, other_response.size
      assert_equal @achievement1.id, other_response.first["id"]
      assert_equal other_ua.achieved_at.as_json, other_response.first["achieved_at"]
      assert_equal({ "status" => "verified", "exams" => 3 }, other_response.first["progress"])

      get user_achievements_url(user_id: @player.id), headers: @player_headers, as: :json
      assert_response :success, "Response was not success. Body: #{response.body}"

      player_response = JSON.parse(response.body)
      assert_equal 1, player_response.size
      assert_equal @achievement1.id, player_response.first["id"]
      assert_equal player_ua.achieved_at.as_json, player_response.first["achieved_at"]
      assert_equal({ "status" => "completed", "exams" => 1 }, player_response.first["progress"])
    end

    test "should allow authenticated admin to view another user's achievements" do
      get user_achievements_url(user_id: @player.id), headers: @admin_headers, as: :json
      assert_response :success, "Response was not success. Body: #{response.body}"

      response_json = JSON.parse(response.body)
      assert_kind_of Array, response_json
      assert_equal 1, response_json.size
      assert_equal @achievement1.id, response_json.first["id"]
    end

    test "should return 404 when querying by facebook_id instead of numeric id" do
      get player_achievements_url(player_id: @player.facebook_id), headers: @player_headers, as: :json
      assert_response :not_found

      response_json = JSON.parse(response.body)
      assert_equal "Usuario no encontrado", response_json["error"]
    end

    test "should return 404 if player not found when authenticated" do
      get player_achievements_url(player_id: 999_999), headers: @admin_headers, as: :json
      assert_response :not_found

      response_json = JSON.parse(response.body)
      assert_equal "Usuario no encontrado", response_json["error"]
    end

    test "should return empty list if authenticated player has no achievements" do
      UserAchievement.where(user: @other_player).destroy_all

      get player_achievements_url(player_id: @other_player.id), headers: @other_player_headers, as: :json
      assert_response :success

      response_json = JSON.parse(response.body)
      assert_empty response_json
    end
  end
end
