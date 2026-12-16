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
      assert User.find_by(id: @player.id), "User with ID #{@player.id} not found in DB before GET request."
      assert UserAchievement.find_by(user_id: @player.id, achievement_id: @achievement1.id), "UserAchievement link not found in DB for user #{@player.id} and achievement #{@achievement1.id} before GET."

      get player_achievements_url(player_id: @player.id), headers: @player_headers, as: :json
      assert_response :success, "Response was not success. Body: #{response.body}"

      response_json = JSON.parse(response.body)
      assert_kind_of Array, response_json

      if response_json.any?
        ach_json = response_json.first
        assert ach_json.key?("id")
        assert ach_json.key?("name")
        assert ach_json.key?("description")
        assert ach_json.key?("icon_url")
        assert ach_json.key?("points")
        if ach_json.key?("achieved_at")
          assert_nothing_raised { Time.iso8601(ach_json["achieved_at"]) } if ach_json["achieved_at"]
        end
        if ach_json.key?("progress")
          assert_kind_of Hash, ach_json["progress"] if ach_json["progress"].present?
        end

        assert_not ach_json.key?("criteria")
        assert_not ach_json.key?("created_at")
        assert_not ach_json.key?("updated_at")
      end
    end

    test "should allow authenticated admin to view another user's achievements" do
      get user_achievements_url(user_id: @player.id), headers: @admin_headers, as: :json
      assert_response :success, "Response was not success. Body: #{response.body}"

      response_json = JSON.parse(response.body)
      assert_kind_of Array, response_json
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
