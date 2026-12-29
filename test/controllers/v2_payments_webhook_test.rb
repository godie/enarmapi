require "test_helper"

class V2PaymentsWebhookTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @user = users(:player_one)
  end

  def signed_header(payload)
    secret = "whsec_synthetic_test_secret"
    timestamp = Time.current.to_i
    signature = OpenSSL::HMAC.hexdigest("SHA256", secret, "#{timestamp}.#{payload}")
    { "Stripe-Signature" => "t=#{timestamp},v1=#{signature}" }
  end

  test "webhook does not require JWT auth (Stripe does not send one)" do
    # Stripe manda Stripe-Signature, no Authorization. Si el endpoint exigiera
    # JWT responderia 401 en vez de procesar el evento.
    Stripe::Webhook.stubs(:construct_event).raises(Stripe::SignatureVerificationError.new("bad signature", "hdr"))

    post "/v2/payments/webhook",
      params: { type: "checkout.session.completed" }.to_json,
      headers: { "Content-Type" => "application/json" }

    assert_response :bad_request
  end

  test "webhook remains available when the stripe flag is OFF" do
    ENV.delete("FEATURE_STRIPE")
    Stripe::Webhook.stubs(:construct_event).returns(stub(type: "unhandled.event"))

    post "/v2/payments/webhook",
      params: {}.to_json,
      headers: { "Content-Type" => "application/json" }

    assert_response :success
    assert_equal true, JSON.parse(response.body)["received"]
  end

  test "webhook activates the subscription on checkout.session.completed when paid" do
    checkout_session = stub(
      subscription: "sub_123",
      customer: "cus_123",
      payment_status: "paid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_difference("Subscription.count", 1) do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    subscription = Subscription.order(:id).last
    assert_equal @user.id, subscription.user_id
    assert_equal "premium_monthly", subscription.plan
    assert_equal "active", subscription.status
    assert_equal "sub_123", subscription.stripe_subscription_id
  end

  test "webhook activates the subscription on checkout.session.completed when no_payment_required" do
    checkout_session = stub(
      subscription: "sub_trial_123",
      customer: "cus_123",
      payment_status: "no_payment_required",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_difference("Subscription.count", 1) do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    subscription = Subscription.find_by!(stripe_subscription_id: "sub_trial_123")
    assert_equal @user.id, subscription.user_id
    assert_equal "premium_monthly", subscription.plan
    assert_equal "active", subscription.status
  end

  test "webhook records incomplete subscription on checkout.session.completed when unpaid" do
    checkout_session = stub(
      subscription: "sub_unpaid_123",
      customer: "cus_123",
      payment_status: "unpaid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_difference("Subscription.count", 1) do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    subscription = Subscription.find_by!(stripe_subscription_id: "sub_unpaid_123")
    assert_equal @user.id, subscription.user_id
    assert_equal "premium_monthly", subscription.plan
    assert_equal "incomplete", subscription.status
  end

  test "webhook records incomplete subscription on checkout.session.completed when payment_status is missing" do
    checkout_session = stub(
      subscription: "sub_missing_status_123",
      customer: "cus_123",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_difference("Subscription.count", 1) do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    subscription = Subscription.find_by!(stripe_subscription_id: "sub_missing_status_123")
    assert_equal "incomplete", subscription.status
  end

  test "webhook ignores checkout.session.completed when subscription is nil and does not overwrite nil rows" do
    existing = Subscription.create!(
      user: users(:player_two),
      plan: "premium_monthly",
      status: "incomplete",
      stripe_subscription_id: nil,
      stripe_customer_id: "cus_existing"
    )
    checkout_session = stub(
      subscription: nil,
      customer: "cus_123",
      payment_status: "paid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_no_difference("Subscription.count") do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    existing.reload
    assert_equal users(:player_two).id, existing.user_id
    assert_equal "incomplete", existing.status
    assert_equal "cus_existing", existing.stripe_customer_id
  end

  test "webhook checkout.session.completed is idempotent and does not downgrade an active subscription on unpaid replay" do
    subscription = Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "active",
      stripe_subscription_id: "sub_replay_123",
      stripe_customer_id: "cus_123"
    )
    checkout_session = stub(
      subscription: "sub_replay_123",
      customer: "cus_123",
      payment_status: "unpaid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_no_difference("Subscription.count") do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    assert_equal "active", subscription.reload.status
  end

  test "webhook activates incomplete subscription on checkout.session.async_payment_succeeded" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "incomplete",
      stripe_subscription_id: "sub_async_ok",
      stripe_customer_id: "cus_123"
    )
    payload = {
      id: "evt_async_ok_1",
      type: "checkout.session.async_payment_succeeded",
      data: {
        object: {
          subscription: "sub_async_ok",
          customer: "cus_123",
          payment_status: "paid",
          metadata: { user_id: @user.id.to_s, plan: "premium_monthly" }
        }
      }
    }.to_json

    assert_no_difference("Subscription.count") do
      post "/v2/payments/webhook",
        params: payload,
        headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))
    end

    assert_response :success
    assert_equal "active", subscription.reload.status
  end

  test "webhook creates active subscription on checkout.session.async_payment_succeeded when delivered out of order" do
    checkout_session = stub(
      subscription: "sub_async_ooo",
      customer: "cus_123",
      payment_status: "paid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.async_payment_succeeded", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_difference("Subscription.count", 1) do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    subscription = Subscription.find_by!(stripe_subscription_id: "sub_async_ooo")
    assert_equal @user.id, subscription.user_id
    assert_equal "premium_monthly", subscription.plan
    assert_equal "active", subscription.status
  end

  test "webhook ignores checkout.session.async_payment_succeeded when subscription is nil" do
    checkout_session = stub(
      subscription: nil,
      customer: "cus_123",
      payment_status: "paid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.async_payment_succeeded", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_no_difference("Subscription.count") do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
  end

  test "webhook marks subscription incomplete_expired on checkout.session.async_payment_failed" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user,
      plan: "premium_monthly",
      status: "incomplete",
      stripe_subscription_id: "sub_async_fail",
      stripe_customer_id: "cus_123"
    )
    payload = {
      id: "evt_async_fail_1",
      type: "checkout.session.async_payment_failed",
      data: {
        object: {
          subscription: "sub_async_fail",
          customer: "cus_123",
          payment_status: "unpaid",
          metadata: { user_id: @user.id.to_s, plan: "premium_monthly" }
        }
      }
    }.to_json

    assert_no_difference("Subscription.count") do
      post "/v2/payments/webhook",
        params: payload,
        headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))
    end

    assert_response :success
    assert_equal "incomplete_expired", subscription.reload.status
  end

  def async_failure_payload(sub_id)
    {
      id: "evt_async_fail_delayed_#{SecureRandom.hex(3)}",
      type: "checkout.session.async_payment_failed",
      data: {
        object: {
          subscription: sub_id,
          customer: "cus_123",
          payment_status: "unpaid",
          metadata: { user_id: @user.id.to_s, plan: "premium_monthly" }
        }
      }
    }.to_json
  end

  test "a delayed or repeated failure event never downgrades a settled subscription" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")

    %w[active trialing past_due].each do |settled_status|
      subscription = Subscription.create!(
        user: @user, plan: "premium_monthly", status: settled_status,
        stripe_subscription_id: "sub_settled_#{settled_status}",
        stripe_customer_id: "cus_123"
      )
      payload = async_failure_payload(subscription.stripe_subscription_id)

      2.times do
        post "/v2/payments/webhook",
             params: payload,
             headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))
        assert_response :success
        assert_equal settled_status, subscription.reload.status
      end
    end
  end

  test "duplicate failure events on an incomplete subscription are idempotent" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "incomplete",
      stripe_subscription_id: "sub_dup_fail", stripe_customer_id: "cus_123"
    )
    payload = async_failure_payload(subscription.stripe_subscription_id)

    2.times do
      post "/v2/payments/webhook",
           params: payload,
           headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))
      assert_response :success
      assert_equal "incomplete_expired", subscription.reload.status
    end
  end

  test "webhook does not create a subscription on checkout.session.async_payment_failed when no match exists" do
    checkout_session = stub(
      subscription: "sub_nonexistent",
      customer: "cus_123",
      payment_status: "unpaid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.async_payment_failed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_no_difference("Subscription.count") do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    assert_nil Subscription.find_by(stripe_subscription_id: "sub_nonexistent")
  end

  test "modern signed webhook reads current_period_end from the subscription item" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_123", stripe_customer_id: "cus_123"
    )
    period_end = Time.utc(2027, 3, 1).to_i
    # Formato Basil: el periodo esta en items.data, no en la suscripcion.
    payload = {
      id: "evt_synthetic_1", type: "customer.subscription.updated",
      data: { object: {
        id: "sub_123", status: "past_due",
        items: { data: [ { id: "si_1", current_period_end: period_end } ] }
      } }
    }.to_json
    post "/v2/payments/webhook", params: payload,
         headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))

    assert_response :success
    subscription.reload
    assert_equal "past_due", subscription.status
    assert_equal Time.at(period_end), subscription.current_period_end
  end

  test "multiple subscription items use the latest period end regardless of order" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_123", stripe_customer_id: "cus_123"
    )
    later = Time.utc(2027, 6, 1).to_i
    earlier = Time.utc(2027, 3, 1).to_i
    [ [ later, earlier ], [ earlier, later ] ].each do |ends|
      payload = {
        id: "evt_synthetic_multi", type: "customer.subscription.updated",
        data: { object: {
          id: "sub_123", status: "active",
          items: { data: ends.each_with_index.map { |e, i| { id: "si_#{i}", current_period_end: e } } }
        } }
      }.to_json
      post "/v2/payments/webhook", params: payload,
           headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))
      assert_response :success
      assert_equal Time.at(later), subscription.reload.current_period_end
    end
  end

  test "legacy webhook with top-level current_period_end still works" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_123", stripe_customer_id: "cus_123"
    )
    period_end = Time.utc(2027, 4, 1).to_i
    payload = {
      id: "evt_synthetic_2", type: "customer.subscription.updated",
      data: { object: { id: "sub_123", status: "active", current_period_end: period_end } }
    }.to_json
    post "/v2/payments/webhook", params: payload,
         headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))

    assert_response :success
    assert_equal Time.at(period_end), subscription.reload.current_period_end
  end

  test "webhook syncs cancel_at_period_end on customer.subscription.updated" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      cancel_at_period_end: false,
      stripe_subscription_id: "sub_cancel_sync", stripe_customer_id: "cus_123"
    )
    period_end = Time.utc(2027, 5, 1).to_i
    payload = {
      id: "evt_cancel_sync_1", type: "customer.subscription.updated",
      data: { object: {
        id: "sub_cancel_sync", status: "active", cancel_at_period_end: true,
        items: { data: [ { id: "si_1", current_period_end: period_end } ] }
      } }
    }.to_json

    post "/v2/payments/webhook", params: payload,
         headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))

    assert_response :success
    subscription.reload
    assert_equal true, subscription.cancel_at_period_end
    assert_equal Time.at(period_end), subscription.current_period_end
  end

  test "webhook marks UserCoupon used_at idempotently on settled checkout.session.completed" do
    coupon = Coupon.create!(
      code: "ENARM20",
      coupon_type: "percentage",
      expiration_date: 1.week.from_now,
      percent_off: 20,
      stripe_promotion_code_id: "promo_enarm20"
    )
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_paid")
    assert CouponRedemptionService.record_checkout_session!(
      user_coupon: user_coupon, token: "tok_paid", session_id: "cs_paid"
    )
    checkout_session = stub(
      id: "cs_paid",
      subscription: "sub_coupon_paid",
      customer: "cus_123",
      payment_status: "paid",
      metadata: {
        "user_id" => @user.id.to_s,
        "plan" => "premium_monthly",
        "user_coupon_id" => user_coupon.id.to_s,
        "reservation_token" => "tok_paid"
      }
    )
    event = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    post "/v2/payments/webhook",
      params: {}.to_json,
      headers: { "Content-Type" => "application/json" }

    assert_response :success
    first_used_at = user_coupon.reload.used_at
    assert_not_nil first_used_at

    # Replay must be idempotent and keep the original used_at timestamp
    travel 5.minutes do
      event_replay = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
      Stripe::Webhook.stubs(:construct_event).returns(event_replay)
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
      assert_response :success
    end

    assert_equal first_used_at, user_coupon.reload.used_at
  end

  test "webhook does not burn UserCoupon on unpaid checkout.session.completed and marks it on async_payment_succeeded" do
    coupon = Coupon.create!(
      code: "ASYNC20",
      coupon_type: "percentage",
      expiration_date: 1.week.from_now,
      percent_off: 20,
      stripe_promotion_code_id: "promo_async20"
    )
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_async")
    assert CouponRedemptionService.record_checkout_session!(
      user_coupon: user_coupon, token: "tok_async", session_id: "cs_async"
    )

    unpaid_session = stub(
      id: "cs_async",
      subscription: "sub_coupon_async",
      customer: "cus_123",
      payment_status: "unpaid",
      metadata: {
        "user_id" => @user.id.to_s,
        "plan" => "premium_monthly",
        "user_coupon_id" => user_coupon.id.to_s,
        "reservation_token" => "tok_async"
      }
    )
    Stripe::Webhook.stubs(:construct_event).returns(
      mock(type: "checkout.session.completed", data: mock(object: unpaid_session))
    )

    post "/v2/payments/webhook",
      params: {}.to_json,
      headers: { "Content-Type" => "application/json" }

    assert_response :success
    assert_nil user_coupon.reload.used_at

    paid_async_session = stub(
      id: "cs_async",
      subscription: "sub_coupon_async",
      customer: "cus_123",
      payment_status: "paid",
      metadata: {
        "user_id" => @user.id.to_s,
        "plan" => "premium_monthly",
        "user_coupon_id" => user_coupon.id.to_s,
        "reservation_token" => "tok_async"
      }
    )
    Stripe::Webhook.stubs(:construct_event).returns(
      mock(type: "checkout.session.async_payment_succeeded", data: mock(object: paid_async_session))
    )

    post "/v2/payments/webhook",
      params: {}.to_json,
      headers: { "Content-Type" => "application/json" }

    assert_response :success
    assert_not_nil user_coupon.reload.used_at
  end

  test "webhook does not consume the active generation on a stale settlement event" do
    coupon = Coupon.create!(code: "TOKEN20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_token20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_active")
    CouponRedemptionService.record_checkout_session!(user_coupon: user_coupon, token: "tok_active", session_id: "cs_active")
    checkout_session = stub(
      id: "cs_old",
      subscription: "sub_token", customer: "cus_123", payment_status: "paid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly",
                  "user_coupon_id" => user_coupon.id.to_s, "reservation_token" => "tok_old" }
    )
    Stripe::Webhook.stubs(:construct_event).returns(
      mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    )

    post "/v2/payments/webhook", params: {}.to_json, headers: { "Content-Type" => "application/json" }

    assert_response :success
    user_coupon.reload
    assert_nil user_coupon.used_at
    assert_not_nil user_coupon.payment_pending_at
    assert_equal "tok_active", user_coupon.reservation_token
    assert_equal "cs_active", user_coupon.stripe_checkout_session_id
  end

  test "a late completion after the local TTL never replaces the first session and consumes it" do
    coupon = Coupon.create!(code: "LATEPAY20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_latepay20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    t0 = Time.current
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_first", now: t0)
    assert CouponRedemptionService.record_checkout_session!(
      user_coupon: user_coupon, token: "tok_first", session_id: "cs_first"
    )

    travel_to t0 + 2.hours do
      assert_not CouponRedemptionService.reserve!(user_coupon: user_coupon.reload, token: "tok_second")

      completed_session = stub(
        id: "cs_first",
        subscription: "sub_latepay",
        customer: "cus_123",
        payment_status: "paid",
        metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly",
                    "user_coupon_id" => user_coupon.id.to_s, "reservation_token" => "tok_first" }
      )
      Stripe::Webhook.stubs(:construct_event).returns(
        mock(type: "checkout.session.completed", data: mock(object: completed_session))
      )

      post "/v2/payments/webhook", params: {}.to_json, headers: { "Content-Type" => "application/json" }

      assert_response :success
      user_coupon.reload
      assert_not_nil user_coupon.used_at
      assert_nil user_coupon.reservation_token
      assert_nil user_coupon.stripe_checkout_session_id
      assert_nil user_coupon.payment_pending_at
      assert_equal "active", Subscription.find_by(stripe_subscription_id: "sub_latepay").status
    end
  end

  test "a verified settlement for a released generation requires reconciliation" do
    coupon = Coupon.create!(code: "RECON20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_recon20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_old")
    assert CouponRedemptionService.record_checkout_session!(
      user_coupon: user_coupon, token: "tok_old", session_id: "cs_old"
    )
    assert CouponRedemptionService.release!(user_coupon: user_coupon, token: "tok_old", session_id: "cs_old")
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon.reload, token: "tok_new")
    assert CouponRedemptionService.record_checkout_session!(
      user_coupon: user_coupon, token: "tok_new", session_id: "cs_new"
    )

    completed_session = stub(
      id: "cs_old",
      subscription: "sub_recon",
      customer: "cus_123",
      payment_status: "paid",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly",
                  "user_coupon_id" => user_coupon.id.to_s, "reservation_token" => "tok_old" }
    )
    Stripe::Webhook.stubs(:construct_event).returns(
      mock(type: "checkout.session.completed", data: mock(object: completed_session))
    )

    post "/v2/payments/webhook", params: {}.to_json, headers: { "Content-Type" => "application/json" }

    assert_response :success
    user_coupon.reload
    assert_nil user_coupon.used_at
    assert_not_nil user_coupon.payment_pending_at
    assert_equal "tok_new", user_coupon.reservation_token
    assert_equal "cs_new", user_coupon.stripe_checkout_session_id
  end

  test "unpaid async checkout blocks re-reservation past 30 minutes until settlement" do
    coupon = Coupon.create!(code: "LOCK20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_lock20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    t0 = Time.current
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_session_a", now: t0)
    assert CouponRedemptionService.record_checkout_session!(
      user_coupon: user_coupon, token: "tok_session_a", session_id: "cs_session_a"
    )

    unpaid_session = stub(
      id: "cs_session_a",
      subscription: "sub_lock_a",
      customer: "cus_123",
      payment_status: "unpaid",
      metadata: {
        "user_id" => @user.id.to_s,
        "plan" => "premium_monthly",
        "user_coupon_id" => user_coupon.id.to_s,
        "reservation_token" => "tok_session_a"
      }
    )
    Stripe::Webhook.stubs(:construct_event).returns(
      mock(type: "checkout.session.completed", data: mock(object: unpaid_session))
    )

    post "/v2/payments/webhook", params: {}.to_json, headers: { "Content-Type" => "application/json" }

    assert_response :success
    user_coupon.reload
    assert_nil user_coupon.used_at
    assert_not_nil user_coupon.payment_pending_at
    assert_equal "cs_session_a", user_coupon.stripe_checkout_session_id

    # Even after the local TTL, a new reservation must be refused while payment is pending
    assert_not CouponRedemptionService.reserve!(
      user_coupon: user_coupon,
      token: "tok_session_b",
      now: t0 + 31.minutes
    )

    paid_async_session = stub(
      id: "cs_session_a",
      subscription: "sub_lock_a",
      customer: "cus_123",
      payment_status: "paid",
      metadata: {
        "user_id" => @user.id.to_s,
        "plan" => "premium_monthly",
        "user_coupon_id" => user_coupon.id.to_s,
        "reservation_token" => "tok_session_a"
      }
    )
    Stripe::Webhook.stubs(:construct_event).returns(
      mock(type: "checkout.session.async_payment_succeeded", data: mock(object: paid_async_session))
    )

    post "/v2/payments/webhook", params: {}.to_json, headers: { "Content-Type" => "application/json" }

    assert_response :success
    user_coupon.reload
    assert_not_nil user_coupon.used_at
    assert_nil user_coupon.payment_pending_at
    assert_nil user_coupon.stripe_checkout_session_id
  end

  test "async payment failure releases the pending payment lock and allows re-reservation" do
    coupon = Coupon.create!(code: "FAIL20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_fail20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_fail")
    assert CouponRedemptionService.record_checkout_session!(user_coupon: user_coupon, token: "tok_fail", session_id: "cs_fail")
    assert CouponRedemptionService.mark_payment_pending!(
      user_coupon_id: user_coupon.id, token: "tok_fail", session_id: "cs_fail"
    )
    checkout_session = stub(
      id: "cs_fail",
      subscription: "sub_fail",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly",
                  "user_coupon_id" => user_coupon.id.to_s, "reservation_token" => "tok_fail" }
    )
    Stripe::Webhook.stubs(:construct_event).returns(
      mock(type: "checkout.session.async_payment_failed", data: mock(object: checkout_session))
    )

    post "/v2/payments/webhook", params: {}.to_json, headers: { "Content-Type" => "application/json" }

    assert_response :success
    user_coupon.reload
    assert_nil user_coupon.reserved_at
    assert_nil user_coupon.reservation_token
    assert_nil user_coupon.stripe_checkout_session_id
    assert_nil user_coupon.payment_pending_at
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_retry")
  end

  test "checkout.session.expired releases the matching coupon reservation cleanly" do
    coupon = Coupon.create!(code: "EXP20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_exp20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_exp")
    assert CouponRedemptionService.record_checkout_session!(
      user_coupon: user_coupon, token: "tok_exp", session_id: "cs_exp"
    )
    checkout_session = stub(
      id: "cs_exp",
      metadata: {
        "user_id" => @user.id.to_s,
        "plan" => "premium_monthly",
        "user_coupon_id" => user_coupon.id.to_s,
        "reservation_token" => "tok_exp"
      }
    )
    Stripe::Webhook.stubs(:construct_event).returns(
      mock(type: "checkout.session.expired", data: mock(object: checkout_session))
    )

    post "/v2/payments/webhook", params: {}.to_json, headers: { "Content-Type" => "application/json" }

    assert_response :success
    user_coupon.reload
    assert_nil user_coupon.reserved_at
    assert_nil user_coupon.reservation_token
    assert_nil user_coupon.stripe_checkout_session_id
    assert_nil user_coupon.payment_pending_at
  end

  test "a late expired event from a previous generation does not clear the new reservation" do
    coupon = Coupon.create!(code: "LATE20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_late20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_old")
    assert CouponRedemptionService.record_checkout_session!(user_coupon: user_coupon, token: "tok_old", session_id: "cs_old")

    travel_to 2.days.from_now do
      assert CouponRedemptionService.release!(user_coupon: user_coupon, token: "tok_old", session_id: "cs_old")
      assert CouponRedemptionService.reserve!(user_coupon: user_coupon.reload, token: "tok_new")
      assert CouponRedemptionService.record_checkout_session!(user_coupon: user_coupon, token: "tok_new", session_id: "cs_new")

      old_event = stub(
        id: "cs_old",
        metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly",
                    "user_coupon_id" => user_coupon.id.to_s, "reservation_token" => "tok_old" }
      )
      Stripe::Webhook.stubs(:construct_event).returns(
        mock(type: "checkout.session.expired", data: mock(object: old_event))
      )

      post "/v2/payments/webhook", params: {}.to_json, headers: { "Content-Type" => "application/json" }

      assert_response :success
      user_coupon.reload
      assert_equal "tok_new", user_coupon.reservation_token
      assert_equal "cs_new", user_coupon.stripe_checkout_session_id
      assert_not_nil user_coupon.reserved_at
    end
  end
end
