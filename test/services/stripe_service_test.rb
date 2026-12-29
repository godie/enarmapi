require "test_helper"

class StripeServiceTest < ActiveSupport::TestCase
  fixtures :users

  setup do
    @previous_coupons_flag = ENV["FEATURE_COUPONS"]
    ENV["FEATURE_COUPONS"] = "true"
    @user = users(:player_one)
  end

  teardown do
    ENV["FEATURE_COUPONS"] = @previous_coupons_flag
  end

  test "raises NotConfigured without a secret key" do
    StripeService.stubs(:secret_key).returns(nil)

    error = assert_raises(StripeService::NotConfigured) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly", success_url: "https://a.test/ok", cancel_url: "https://a.test/ko"
      )
    end
    assert_match(/STRIPE_SECRET_KEY/, error.message)
  end

  test "raises UnknownPlan for an unknown plan" do
    assert_raises(StripeService::UnknownPlan) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "nope", success_url: "https://a.test/ok", cancel_url: "https://a.test/ko"
      )
    end
  end

  test "creates a subscription checkout session in MXN" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")

    expected = {
      mode: "subscription",
      line_items: [ {
        price_data: {
          currency: "mxn",
          unit_amount: 9900,
          recurring: { interval: "month" },
          product_data: { name: "ENARM Premium Mensual" }
        },
        quantity: 1
      } ],
      success_url: "https://enarm.test/ok",
      cancel_url: "https://enarm.test/ko",
      client_reference_id: @user.id.to_s,
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" },
      subscription_data: { metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" } },
      customer_email: @user.email
    }

    Stripe::Checkout::Session.expects(:create).with(expected).returns(stub(url: "https://checkout.stripe.com/x", id: "cs_1"))

    session = StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly", success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko"
    )

    assert_equal "https://checkout.stripe.com/x", session.url
  end

  test "uses the configured price id when present" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    ENV["STRIPE_PRICE_PREMIUM_MONTHLY"] = "price_abc"

    Stripe::Checkout::Session.expects(:create).with { |params|
      params[:line_items].first == { price: "price_abc", quantity: 1 }
    }.returns(stub(url: "https://checkout.stripe.com/x", id: "cs_1"))

    StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly", success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko"
    )
  ensure
    ENV.delete("STRIPE_PRICE_PREMIUM_MONTHLY")
  end

  test "app_url strips trailing slashes and falls back to default when blank" do
    original_app_url = ENV["APP_URL"]

    ENV["APP_URL"] = "https://enarm.test///"
    assert_equal "https://enarm.test", StripeService.app_url

    ENV["APP_URL"] = ""
    assert_equal StripeService::DEFAULT_APP_URL, StripeService.app_url

    ENV.delete("APP_URL")
    assert_equal StripeService::DEFAULT_APP_URL, StripeService.app_url
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "rejects malformed APP_URL values with FrontendUrl::InvalidOrigin without calling Stripe" do
    original_app_url = ENV["APP_URL"]
    StripeService.stubs(:secret_key).returns("sk_test_123")
    Stripe::Checkout::Session.expects(:create).never

    malformed_app_urls = [
      "https://enarm.test?foo=bar",
      "https://enarm.test?",
      "https://enarm.test#section",
      "https://enarm.test#",
      "https://user:pass@enarm.test",
      "https://user@enarm.test",
      "https://@enarm.test",
      "https://enarm.test/subpath",
      "http://enarm.test",
      "https://enarm.test:",
      "https://enarm.test:65536",
      "https://enarm..test",
      "ftp://enarm.test",
      "javascript:alert(1)",
      "not a url"
    ]

    malformed_app_urls.each do |bad_app_url|
      ENV["APP_URL"] = bad_app_url

      assert_raises(FrontendUrl::InvalidOrigin, "Expected APP_URL #{bad_app_url.inspect} to be rejected") do
        StripeService.app_url
      end

      assert_raises(FrontendUrl::InvalidOrigin, "Expected checkout with APP_URL #{bad_app_url.inspect} to fail") do
        StripeService.create_checkout_session(
          user: @user,
          plan_id: "premium_monthly",
          success_url: "https://enarm.test/dashboard?payment=success",
          cancel_url: "https://enarm.test/checkout?payment=cancelled"
        )
      end
    end
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "rejects off-origin success_url without calling Stripe" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    Stripe::Checkout::Session.expects(:create).never

    assert_raises(StripeService::InvalidRedirectUrl) do
      StripeService.create_checkout_session(
        user: @user,
        plan_id: "premium_monthly",
        success_url: "https://example.invalid/marker-success",
        cancel_url: "https://enarm.test/checkout?payment=cancelled"
      )
    end
  end

  test "rejects off-origin cancel_url without calling Stripe" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    Stripe::Checkout::Session.expects(:create).never

    assert_raises(StripeService::InvalidRedirectUrl) do
      StripeService.create_checkout_session(
        user: @user,
        plan_id: "premium_monthly",
        success_url: "https://enarm.test/dashboard?payment=success",
        cancel_url: "https://example.invalid/marker-cancel"
      )
    end
  end

  test "rejects non-http, relative, mismatched scheme, and mismatched port redirect URLs" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    Stripe::Checkout::Session.expects(:create).never

    invalid_urls = [
      "javascript:alert(1)",
      "/dashboard?payment=success",
      "//example.invalid/dashboard",
      "http://enarm.test/dashboard?payment=success",
      "https://enarm.test:8443/dashboard?payment=success",
      "https://enarm.test@example.invalid/dashboard"
    ]

    invalid_urls.each do |bad_url|
      assert_raises(StripeService::InvalidRedirectUrl, "Expected #{bad_url.inspect} to be rejected") do
        StripeService.create_checkout_session(
          user: @user,
          plan_id: "premium_monthly",
          success_url: bad_url,
          cancel_url: "https://enarm.test/checkout?payment=cancelled"
        )
      end
    end
  end

  test "cancel_subscription_at_period_end updates stripe subscription with cancel_at_period_end true" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    stripe_sub = stub(id: "sub_cancel_1", status: "active", cancel_at_period_end: true)
    Stripe::Subscription.expects(:update).with("sub_cancel_1", { cancel_at_period_end: true }).returns(stripe_sub)

    result = StripeService.cancel_subscription_at_period_end("sub_cancel_1")
    assert_equal true, result.cancel_at_period_end
  end

  test "cancel_subscription_at_period_end raises NotConfigured without a secret key" do
    StripeService.stubs(:secret_key).returns(nil)

    assert_raises(StripeService::NotConfigured) do
      StripeService.cancel_subscription_at_period_end("sub_cancel_1")
    end
  end

  test "applies Stripe discounts with an expiry margin and binds one session to the reservation" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "ENARM20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_promotion_code_id: "promo_enarm20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    before = Time.current

    Stripe::Checkout::Session.expects(:create).with { |params, opts|
      params[:discounts] == [ { promotion_code: "promo_enarm20" } ] &&
        !params.key?(:allow_promotion_codes) &&
        params[:expires_at] >= (before + 30.minutes + 5.minutes).to_i &&
        params[:metadata]["reservation_token"].present? &&
        params[:subscription_data][:metadata]["reservation_token"] == params[:metadata]["reservation_token"] &&
        opts[:idempotency_key] == "coupon-#{user_coupon.id}-#{params[:metadata]["reservation_token"]}"
    }.returns(stub(url: "https://checkout.stripe.com/disc", id: "cs_disc"))

    session = StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly",
      success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
      coupon_code: "enarm20"
    )

    assert_equal "https://checkout.stripe.com/disc", session.url
    user_coupon.reload
    assert_not_nil user_coupon.reservation_token
    assert_equal "cs_disc", user_coupon.stripe_checkout_session_id
    assert_equal [ { "promotion_code" => "promo_enarm20" } ], JSON.parse(user_coupon.checkout_params)["discounts"]
  end

  test "indeterminate provider error keeps the reservation and retry reuses the same idempotency key" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "RETRY20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_retry20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    keys = []
    payloads = []
    Stripe::Checkout::Session.expects(:create).twice.with { |params, opts|
      keys << opts[:idempotency_key]
      payloads << params
      true
    }.raises(Stripe::APIConnectionError.new("network timeout")).then.returns(stub(url: "https://enarm.test/x", id: "cs_retry"))

    assert_raises(Stripe::APIConnectionError) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
        coupon_code: "RETRY20"
      )
    end
    user_coupon.reload
    assert_not_nil user_coupon.reservation_token
    assert_nil user_coupon.stripe_checkout_session_id

    # Cambios de configuracion entre intentos no alteran el payload del reintento.
    @user.update!(email: "otro@example.com")
    coupon.update_columns(stripe_coupon_id: "coupon_retry20_cambio")

    session = StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly",
      success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
      coupon_code: "RETRY20"
    )
    assert_equal "cs_retry", session.id
    assert_equal 1, keys.uniq.size
    assert_equal 1, payloads.map { |params| JSON.generate(params) }.uniq.size
    assert_equal "cs_retry", user_coupon.reload.stripe_checkout_session_id
  end

  test "idempotently confirms the same session when the first response was lost after binding" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "CONFIRM20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_confirm20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    keys = []
    Stripe::Checkout::Session.expects(:create).twice.with { |_params, opts|
      keys << opts[:idempotency_key]
      true
    }.raises(Stripe::APIConnectionError.new("respuesta perdida"))
      .then.returns(stub(url: "https://enarm.test/confirm", id: "cs_confirm"))

    assert_raises(Stripe::APIConnectionError) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
        coupon_code: "CONFIRM20"
      )
    end

    # La sesion ya estaba vinculada cuando se perdio la respuesta al navegador.
    assert CouponRedemptionService.record_checkout_session!(
      user_coupon: user_coupon.reload, token: user_coupon.reservation_token, session_id: "cs_confirm"
    )

    session = StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly",
      success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
      coupon_code: "CONFIRM20"
    )
    assert_equal "cs_confirm", session.id
    assert_equal 1, keys.uniq.size
    assert_equal "cs_confirm", user_coupon.reload.stripe_checkout_session_id
  end

  test "refuses a retry when the remaining expiry window is too short for Stripe" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "SHORT20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_short20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    t0 = Time.current
    payload = JSON.generate({
      mode: "subscription",
      metadata: { "reservation_token" => "tok_short", "plan" => "premium_monthly" },
      expires_at: (t0 + 35.minutes).to_i
    })
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_short", now: t0,
                                           checkout_params: payload)
    Stripe::Checkout::Session.expects(:create).never

    travel_to t0 + 10.minutes do
      assert_raises(StripeService::InvalidCoupon) do
        StripeService.create_checkout_session(
          user: @user, plan_id: "premium_monthly",
          success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
          coupon_code: "SHORT20"
        )
      end
    end
    user_coupon.reload
    assert_equal "tok_short", user_coupon.reservation_token
    assert_equal payload, user_coupon.checkout_params
  end

  test "refuses a retry for a different plan without releasing the reservation" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "PLAN20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_plan20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    payload = JSON.generate({
      mode: "subscription",
      metadata: { "reservation_token" => "tok_plan", "plan" => "premium_otro" },
      expires_at: (Time.current + 35.minutes).to_i
    })
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_plan", checkout_params: payload)
    Stripe::Checkout::Session.expects(:create).never

    assert_raises(StripeService::InvalidCoupon) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
        coupon_code: "PLAN20"
      )
    end

    user_coupon.reload
    assert_equal "tok_plan", user_coupon.reservation_token
    assert_equal payload, user_coupon.checkout_params
    assert_nil user_coupon.stripe_checkout_session_id
    assert_nil user_coupon.payment_pending_at
  end

  test "reuses the active reservation token instead of opening another generation" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "ENARM20B", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_promotion_code_id: "promo_enarm20b")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    payload = JSON.generate({
      mode: "subscription",
      metadata: { "reservation_token" => "tok_other", "plan" => "premium_monthly" },
      expires_at: (Time.current + 35.minutes).to_i
    })
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_other", checkout_params: payload)

    Stripe::Checkout::Session.expects(:create).once.with { |params, opts|
      params["metadata"]["reservation_token"] == "tok_other" &&
        params["expires_at"] == JSON.parse(payload)["expires_at"] &&
        opts[:idempotency_key] == "coupon-#{user_coupon.id}-tok_other"
    }.returns(stub(url: "https://enarm.test/ok", id: "cs_other"))

    session = StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly",
      success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
      coupon_code: "ENARM20B"
    )
    assert_equal "cs_other", session.id
    assert_equal "cs_other", user_coupon.reload.stripe_checkout_session_id
  end

  test "raises InvalidCoupon without calling Stripe when coupon_code is invalid or expired" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    Stripe::Checkout::Session.expects(:create).never

    assert_raises(StripeService::InvalidCoupon) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
        coupon_code: "NOEXISTE"
      )
    end
  end

  test "create_billing_portal_session validates return_url and calls Stripe::BillingPortal::Session.create" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    portal_session = stub(url: "https://billing.stripe.com/p/session/bps_123")

    Stripe::BillingPortal::Session.expects(:create).with(
      customer: "cus_123",
      return_url: "https://enarm.test/suscripcion"
    ).returns(portal_session)

    result = StripeService.create_billing_portal_session(
      customer_id: "cus_123",
      return_url: "https://enarm.test/suscripcion"
    )
    assert_equal "https://billing.stripe.com/p/session/bps_123", result.url
  end

  test "create_billing_portal_session rejects off-origin return_url without calling Stripe" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    Stripe::BillingPortal::Session.expects(:create).never

    assert_raises(StripeService::InvalidRedirectUrl) do
      StripeService.create_billing_portal_session(
        customer_id: "cus_123",
        return_url: "https://evil.example/suscripcion"
      )
    end
  end

  test "create_billing_portal_session raises NotConfigured without a secret key" do
    StripeService.stubs(:secret_key).returns(nil)

    assert_raises(StripeService::NotConfigured) do
      StripeService.create_billing_portal_session(
        customer_id: "cus_123",
        return_url: "https://enarm.test/suscripcion"
      )
    end
  end

  test "list_invoices caps limit at 12 and calls Stripe::Invoice.list" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    invoice_list = stub(data: [])

    Stripe::Invoice.expects(:list).with(customer: "cus_123", limit: 12).returns(invoice_list)

    result = StripeService.list_invoices(customer_id: "cus_123", limit: 50)
    assert_equal invoice_list, result
  end

  test "list_invoices raises NotConfigured without a secret key" do
    StripeService.stubs(:secret_key).returns(nil)

    assert_raises(StripeService::NotConfigured) do
      StripeService.list_invoices(customer_id: "cus_123")
    end
  end
end

# Contrato de generaciones de reserva y consumo de cupones.
class CouponRedemptionServiceTest < ActiveSupport::TestCase
  fixtures :users

  setup do
    @user = users(:player_one)
    @coupon = Coupon.create!(code: "RESERVE20", coupon_type: "percentage",
                             expiration_date: 1.week.from_now, percent_off: 20,
                             stripe_coupon_id: "coupon_reserve20")
    @user_coupon = @user.user_coupons.create!(coupon: @coupon)
  end

  test "record_checkout_session! confirms the same session idempotently and rejects another" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1")
    assert CouponRedemptionService.record_checkout_session!(user_coupon: @user_coupon, token: "tok_1", session_id: "cs_1")
    assert CouponRedemptionService.record_checkout_session!(user_coupon: @user_coupon.reload, token: "tok_1", session_id: "cs_1")
    assert_not CouponRedemptionService.record_checkout_session!(user_coupon: @user_coupon.reload, token: "tok_1", session_id: "cs_2")
    assert_equal "cs_1", @user_coupon.reload.stripe_checkout_session_id
  end

  test "TTL never replaces a bound session; only a terminal release allows a new generation" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1")
    assert CouponRedemptionService.record_checkout_session!(user_coupon: @user_coupon, token: "tok_1", session_id: "cs_1")
    assert_not CouponRedemptionService.reserve!(user_coupon: @user_coupon.reload, token: "tok_2")

    travel_to 2.days.from_now do
      assert_not CouponRedemptionService.reserve!(user_coupon: @user_coupon.reload, token: "tok_2")
      @user_coupon.reload
      assert_equal "tok_1", @user_coupon.reservation_token
      assert_equal "cs_1", @user_coupon.stripe_checkout_session_id

      assert CouponRedemptionService.release!(user_coupon: @user_coupon, token: "tok_1", session_id: "cs_1")
      assert CouponRedemptionService.reserve!(user_coupon: @user_coupon.reload, token: "tok_2")
      @user_coupon.reload
      assert_equal "tok_2", @user_coupon.reservation_token
      assert_nil @user_coupon.stripe_checkout_session_id
    end
  end

  test "reserve! refuses new reservations while payment is pending asynchronously" do
    t0 = Time.current
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1", now: t0)
    assert CouponRedemptionService.record_checkout_session!(user_coupon: @user_coupon, token: "tok_1", session_id: "cs_1")
    assert CouponRedemptionService.mark_payment_pending!(
      user_coupon_id: @user_coupon.id, token: "tok_1", session_id: "cs_1", now: t0
    )

    assert_not CouponRedemptionService.reserve!(
      user_coupon: @user_coupon.reload, token: "tok_2", now: t0 + 2.hours
    )
    assert_equal "tok_1", @user_coupon.reload.reservation_token
  end

  test "consume! requires the active generation and is idempotent" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1")
    assert CouponRedemptionService.record_checkout_session!(user_coupon: @user_coupon, token: "tok_1", session_id: "cs_1")
    assert CouponRedemptionService.mark_payment_pending!(
      user_coupon_id: @user_coupon.id, token: "tok_1", session_id: "cs_1"
    )

    assert_not CouponRedemptionService.consume!(user_coupon_id: @user_coupon.id, token: "tok_other", session_id: "cs_1")
    assert_not CouponRedemptionService.consume!(user_coupon_id: @user_coupon.id, token: "tok_1", session_id: "cs_other")
    assert_nil @user_coupon.reload.used_at

    assert CouponRedemptionService.consume!(user_coupon_id: @user_coupon.id, token: "tok_1", session_id: "cs_1")
    first_used_at = @user_coupon.reload.used_at
    assert_not_nil first_used_at
    assert_nil @user_coupon.reserved_at
    assert_nil @user_coupon.reservation_token
    assert_nil @user_coupon.stripe_checkout_session_id
    assert_nil @user_coupon.payment_pending_at

    assert_not CouponRedemptionService.consume!(user_coupon_id: @user_coupon.id, token: "tok_1", session_id: "cs_1")
    assert_equal first_used_at, @user_coupon.reload.used_at
  end

  test "flag_reconciliation_needed! blocks new reservations without consuming the coupon" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_old")
    assert CouponRedemptionService.release!(user_coupon: @user_coupon, token: "tok_old")
    assert CouponRedemptionService.flag_reconciliation_needed!(user_coupon_id: @user_coupon.id)

    @user_coupon.reload
    assert_nil @user_coupon.used_at
    assert_not_nil @user_coupon.payment_pending_at
    assert_not CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_new")
  end

  test "late expired event for an older generation does not clear a newer reservation" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_old")
    assert CouponRedemptionService.record_checkout_session!(user_coupon: @user_coupon, token: "tok_old", session_id: "cs_old")

    travel_to 2.days.from_now do
      assert CouponRedemptionService.release!(user_coupon: @user_coupon, token: "tok_old", session_id: "cs_old")
      assert CouponRedemptionService.reserve!(user_coupon: @user_coupon.reload, token: "tok_new")
      assert CouponRedemptionService.record_checkout_session!(user_coupon: @user_coupon, token: "tok_new", session_id: "cs_new")

      assert_not CouponRedemptionService.release!(
        user_coupon: @user_coupon, token: "tok_old", session_id: "cs_old"
      )
      assert_not CouponRedemptionService.consume!(
        user_coupon_id: @user_coupon.id, token: "tok_old", session_id: "cs_old"
      )
      @user_coupon.reload
      assert_equal "tok_new", @user_coupon.reservation_token
      assert_equal "cs_new", @user_coupon.stripe_checkout_session_id
      assert_nil @user_coupon.used_at
    end
  end

  test "validate rejects a mapped coupon without a positive local discount" do
    @coupon.update_columns(percent_off: nil, amount_off_cents: nil)
    result = CouponRedemptionService.validate(user: @user, code: "RESERVE20")

    assert_not result.valid?
    assert_equal :not_redeemable, result.reason
  end
end
