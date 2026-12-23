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
    assert_equal false, json_response["subscription"]["cancel_at_period_end"]
    assert_equal subscription.id, json_response["subscription"]["id"]
  end

  test "requires authentication" do
    get "/v2/payments/subscription"

    assert_response :unauthorized
  end

  test "cancels active subscription at period end via Stripe" do
    period_end = Time.utc(2027, 5, 1)
    subscription = Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "active",
      stripe_subscription_id: "sub_cancel_active"
    )
    stripe_sub = stub(
      id: "sub_cancel_active",
      status: "active",
      cancel_at_period_end: true,
      current_period_end: period_end.to_i
    )
    StripeService.expects(:cancel_subscription_at_period_end).with("sub_cancel_active").returns(stripe_sub)

    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal true, json_response["has_subscription"]
    assert_equal true, json_response["subscription"]["cancel_at_period_end"]
    assert_equal "active", json_response["subscription"]["status"]
    assert_equal true, subscription.reload.cancel_at_period_end
    assert_equal period_end, subscription.current_period_end
  end

  test "cancel is idempotent when subscription is already scheduled for cancellation" do
    subscription = Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "active",
      cancel_at_period_end: true,
      stripe_subscription_id: "sub_already_cancelling"
    )
    StripeService.expects(:cancel_subscription_at_period_end).never

    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal true, json_response["subscription"]["cancel_at_period_end"]
    assert_equal subscription.id, json_response["subscription"]["id"]
  end

  test "cancel returns 404 when user has no subscription" do
    Subscription.create!(
      user: users(:player_two),
      plan: "premium_monthly",
      status: "active",
      stripe_subscription_id: "sub_other_user"
    )
    StripeService.expects(:cancel_subscription_at_period_end).never

    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)

    assert_response :not_found
  end

  test "cancel returns 404 when no cancelable subscription or stripe id exists" do
    Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "canceled",
      stripe_subscription_id: "sub_already_canceled"
    )
    StripeService.expects(:cancel_subscription_at_period_end).never

    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)

    assert_response :not_found
    assert_equal "No tienes una suscripción activa para cancelar", json_response["error"]
  end

  test "cancel selects the active subscription even when a newer historical one exists" do
    active = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_active_older", created_at: 2.days.ago
    )
    newer = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "incomplete",
      stripe_subscription_id: "sub_incomplete_newer", created_at: 1.day.ago
    )
    stripe_sub = stub(id: "sub_active_older", status: "active", cancel_at_period_end: true,
                      current_period_end: nil)
    StripeService.expects(:cancel_subscription_at_period_end).with("sub_active_older").returns(stripe_sub)

    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal active.id, json_response["subscription"]["id"]
    assert_equal true, active.reload.cancel_at_period_end
    assert_equal false, newer.reload.cancel_at_period_end
  end

  test "cancel selects the most recent cancelable subscription" do
    older = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_active_old", created_at: 3.days.ago
    )
    newer = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "trialing",
      stripe_subscription_id: "sub_trialing_new", created_at: 1.day.ago
    )
    stripe_sub = stub(id: "sub_trialing_new", status: "trialing", cancel_at_period_end: true,
                      current_period_end: nil)
    StripeService.expects(:cancel_subscription_at_period_end).with("sub_trialing_new").returns(stripe_sub)

    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal newer.id, json_response["subscription"]["id"]
    assert_equal false, older.reload.cancel_at_period_end
    assert_equal true, newer.reload.cancel_at_period_end
  end

  test "cancel returns 502 when Stripe raises an error" do
    Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "active",
      stripe_subscription_id: "sub_stripe_error"
    )
    StripeService.stubs(:cancel_subscription_at_period_end).raises(Stripe::StripeError.new("stripe down"))

    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)

    assert_response :bad_gateway
    assert_equal "No se pudo cancelar la suscripción", json_response["error"]
  end

  test "cancel returns 503 when Stripe is not configured" do
    Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "active",
      stripe_subscription_id: "sub_not_configured"
    )
    StripeService.stubs(:cancel_subscription_at_period_end).raises(StripeService::NotConfigured)

    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)

    assert_response :service_unavailable
  end

  test "cancel requires authentication" do
    post "/v2/payments/subscription/cancel"

    assert_response :unauthorized
  end
end
