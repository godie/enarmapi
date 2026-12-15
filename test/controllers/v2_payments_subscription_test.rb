require "test_helper"

class V2PaymentsSubscriptionTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @user = users(:player_one)
  end

  test "returns no subscription when the user has none" do
    get "/v2/payments/subscription", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal false, json_response["has_subscription"]
    assert_nil json_response["subscription"]
  end

  test "returns the user's subscription" do
    subscription = Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "active",
      stripe_subscription_id: "sub_test_1"
    )

    get "/v2/payments/subscription", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal true, json_response["has_subscription"]
    assert_equal "premium_monthly", json_response["subscription"]["plan"]
    assert_equal "active", json_response["subscription"]["status"]
    assert_equal subscription.id, json_response["subscription"]["id"]
  end

  test "requires authentication" do
    get "/v2/payments/subscription"

    assert_response :unauthorized
  end
end
