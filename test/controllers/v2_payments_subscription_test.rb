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
    assert_equal "ENARM Premium Mensual", json_response["subscription"]["plan_name"]
    assert_equal "active", json_response["subscription"]["status"]
    assert_equal false, json_response["subscription"]["cancel_at_period_end"]
    assert_equal subscription.id, json_response["subscription"]["id"]
  end

  test "prioritizes active subscription ahead of newer incomplete or canceled records" do
    active = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_get_active", created_at: 3.days.ago
    )
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "canceled",
      stripe_subscription_id: "sub_get_canceled", created_at: 2.days.ago
    )
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "incomplete",
      stripe_subscription_id: "sub_get_incomplete", created_at: 1.day.ago
    )

    get "/v2/payments/subscription", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal true, json_response["has_subscription"]
    assert_equal active.id, json_response["subscription"]["id"]
    assert_equal "active", json_response["subscription"]["status"]
    assert_equal "ENARM Premium Mensual", json_response["subscription"]["plan_name"]
  end

  test "prioritizes trialing subscription ahead of newer past_due or incomplete records" do
    trialing = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "trialing",
      stripe_subscription_id: "sub_get_trialing", created_at: 3.days.ago
    )
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_get_past_due", created_at: 2.days.ago
    )
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "incomplete",
      stripe_subscription_id: "sub_get_incomplete_2", created_at: 1.day.ago
    )

    get "/v2/payments/subscription", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal true, json_response["has_subscription"]
    assert_equal trialing.id, json_response["subscription"]["id"]
    assert_equal "trialing", json_response["subscription"]["status"]
  end

  test "prioritizes past_due, unpaid, and paused ahead of newer canceled or incomplete records with has_subscription false" do
    past_due = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_tier2_past_due", created_at: 2.days.ago
    )
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "canceled",
      stripe_subscription_id: "sub_tier3_canceled", created_at: 1.day.ago
    )

    get "/v2/payments/subscription", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal false, json_response["has_subscription"]
    assert_equal past_due.id, json_response["subscription"]["id"]
    assert_equal "past_due", json_response["subscription"]["status"]
    assert_equal "ENARM Premium Mensual", json_response["subscription"]["plan_name"]
  end

  test "returns newest ended or incomplete subscription with has_subscription false when no active or attention row exists" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "incomplete_expired",
      stripe_subscription_id: "sub_old_expired", created_at: 3.days.ago
    )
    canceled = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "canceled",
      stripe_subscription_id: "sub_new_canceled", created_at: 1.day.ago
    )

    get "/v2/payments/subscription", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal false, json_response["has_subscription"]
    assert_equal canceled.id, json_response["subscription"]["id"]
    assert_equal "canceled", json_response["subscription"]["status"]
    assert_equal "ENARM Premium Mensual", json_response["subscription"]["plan_name"]
  end

  test "falls back to raw plan key for plan_name when plan is not in StripeService::PLANS" do
    Subscription.create!(
      user: @user, plan: "legacy_annual", status: "canceled",
      stripe_subscription_id: "sub_legacy_plan"
    )

    get "/v2/payments/subscription", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal false, json_response["has_subscription"]
    assert_equal "legacy_annual", json_response["subscription"]["plan_name"]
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

  test "GET and cancel choose the same active subscription with a Stripe id" do
    manageable = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_manageable"
    )
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: nil
    )
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "canceled",
      stripe_subscription_id: "sub_old_canceled"
    )

    get "/v2/payments/subscription", headers: player_auth_headers(@user)
    assert_response :success
    assert_equal manageable.id, json_response["subscription"]["id"]
    assert_equal true, json_response["has_subscription"]

    StripeService.expects(:cancel_subscription_at_period_end)
                .with("sub_manageable")
                .returns(stub(cancel_at_period_end: true, status: "active", items: nil))
    post "/v2/payments/subscription/cancel", headers: player_auth_headers(@user)
    assert_response :success
    assert_equal manageable.id, json_response["subscription"]["id"]
  end

  test "cancel requires authentication" do
    post "/v2/payments/subscription/cancel"

    assert_response :unauthorized
  end
end
