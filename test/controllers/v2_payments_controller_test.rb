require "test_helper"

class V2PaymentsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @previous_stripe_flag = ENV["FEATURE_STRIPE"]
    @previous_coupons_flag = ENV["FEATURE_COUPONS"]
    ENV["FEATURE_STRIPE"] = "true"
    ENV["FEATURE_COUPONS"] = "true"
    @user = users(:player_one)
  end

  teardown do
    ENV["FEATURE_STRIPE"] = @previous_stripe_flag
    ENV["FEATURE_COUPONS"] = @previous_coupons_flag
  end

  test "rejects checkout session creation when the stripe flag is OFF" do
    ENV.delete("FEATURE_STRIPE")
    StripeService.expects(:create_checkout_session).never

    post "/v2/payments/create-checkout-session", params: { planId: "premium_monthly" },
         headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end

  test "creates a checkout session and returns the url" do
    session = mock(url: "https://checkout.stripe.com/c/pay/cs_test_123", id: "cs_test_123")
    StripeService.expects(:create_checkout_session).returns(session)

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly", successUrl: "https://app.test/ok", cancelUrl: "https://app.test/ko" },
      headers: player_auth_headers(@user)

    assert_response :success
    assert_equal "https://checkout.stripe.com/c/pay/cs_test_123", json_response["url"]
    assert_equal "cs_test_123", json_response["session_id"]
  end

  test "ignores client-supplied external successUrl and cancelUrl and derives them from APP_URL" do
    original_app_url = ENV["APP_URL"]
    ENV["APP_URL"] = "https://enarm.test/"

    session = mock(url: "https://checkout.stripe.com/c/pay/cs_test_456", id: "cs_test_456")
    StripeService.expects(:create_checkout_session).with(
      user: @user,
      plan_id: "premium_monthly",
      success_url: "https://enarm.test/dashboard?payment=success",
      cancel_url: "https://enarm.test/checkout?payment=cancelled"
    ).returns(session)

    post "/v2/payments/create-checkout-session",
      params: {
        planId: "premium_monthly",
        successUrl: "https://example.invalid/marker-success",
        cancelUrl: "https://example.invalid/marker-cancel"
      },
      headers: player_auth_headers(@user)

    assert_response :success
    assert_equal "https://checkout.stripe.com/c/pay/cs_test_456", json_response["url"]
    assert_equal "cs_test_456", json_response["session_id"]
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "returns 400 when StripeService rejects an invalid redirect url" do
    StripeService.stubs(:create_checkout_session).raises(StripeService::InvalidRedirectUrl)

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly" },
      headers: player_auth_headers(@user)

    assert_response :bad_request
    assert_equal "URL de redirección inválida", json_response["error"]
  end

  test "uses canonical default origin when APP_URL is blank or unset" do
    original_app_url = ENV["APP_URL"]
    ENV["APP_URL"] = "   "

    session = mock(url: "https://checkout.stripe.com/c/pay/cs_test_default", id: "cs_test_default")
    StripeService.expects(:create_checkout_session).with(
      user: @user,
      plan_id: "premium_monthly",
      success_url: "#{FrontendUrl::DEFAULT_ORIGIN}/dashboard?payment=success",
      cancel_url: "#{FrontendUrl::DEFAULT_ORIGIN}/checkout?payment=cancelled"
    ).returns(session)

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly" },
      headers: player_auth_headers(@user)

    assert_response :success
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "returns 503 with fixed diagnostic when APP_URL is invalid without calling Stripe" do
    original_app_url = ENV["APP_URL"]
    ENV["APP_URL"] = "https://user:pass@enarm.test?foo=bar#frag"
    StripeService.expects(:create_checkout_session).never

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly" },
      headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal ApplicationController::FRONTEND_ORIGIN_UNAVAILABLE_ERROR, json_response["error"]
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "returns 503 in production when APP_URL uses loopback HTTP without calling Stripe" do
    original_app_url = ENV["APP_URL"]
    ENV["APP_URL"] = "http://localhost:5173"
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))
    FeatureFlags.stubs(:enabled?).with(FeatureFlags::STRIPE, user: anything).returns(true)
    StripeService.expects(:create_checkout_session).never

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly" },
      headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal ApplicationController::FRONTEND_ORIGIN_UNAVAILABLE_ERROR, json_response["error"]
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "returns 400 for an unknown plan" do
    StripeService.stubs(:create_checkout_session).raises(StripeService::UnknownPlan)

    post "/v2/payments/create-checkout-session",
      params: { planId: "plan_inventado" },
      headers: player_auth_headers(@user)

    assert_response :bad_request
    assert_equal "Plan desconocido", json_response["error"]
  end

  test "rejects couponCode while the coupons flag is OFF without calling Stripe" do
    ENV.delete("FEATURE_COUPONS")
    StripeService.expects(:create_checkout_session).never

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly", couponCode: "ENARM20" },
      headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end

  test "forwards couponCode to StripeService when both flags are ON" do
    session = mock(url: "https://checkout.stripe.com/c/pay/cs_coupon", id: "cs_coupon")
    StripeService.expects(:create_checkout_session).with(
      user: @user,
      plan_id: "premium_monthly",
      success_url: "#{FrontendUrl::DEFAULT_ORIGIN}/dashboard?payment=success",
      cancel_url: "#{FrontendUrl::DEFAULT_ORIGIN}/checkout?payment=cancelled",
      coupon_code: "ENARM20"
    ).returns(session)

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly", couponCode: "ENARM20" },
      headers: player_auth_headers(@user)

    assert_response :success
    assert_equal "cs_coupon", json_response["session_id"]
  end

  test "returns 422 when StripeService raises InvalidCoupon" do
    StripeService.stubs(:create_checkout_session).raises(StripeService::InvalidCoupon, "Este cupón ha expirado")

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly", couponCode: "OLD20" },
      headers: player_auth_headers(@user)

    assert_response :unprocessable_content
    assert_equal "Este cupón ha expirado", json_response["error"]
  end

  test "checkout with couponCode creates no discount or reservation while the coupons flag is OFF" do
    ENV.delete("FEATURE_COUPONS")
    coupon = Coupon.create!(code: "DARK20", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_coupon_id: "coupon_dark20")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    Stripe::Checkout::Session.expects(:create).never

    assert_raises(StripeService::InvalidCoupon) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko", coupon_code: "DARK20"
      )
    end
    user_coupon.reload
    assert_nil user_coupon.reserved_at
    assert_nil user_coupon.used_at
  end

  test "normal checkout works with the stripe flag ON and no couponCode" do
    session = mock(url: "https://checkout.stripe.com/c/pay/cs_normal", id: "cs_normal")
    StripeService.expects(:create_checkout_session).returns(session)

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly" },
      headers: player_auth_headers(@user)

    assert_response :success
    assert_equal "cs_normal", json_response["session_id"]
  end

  test "returns 503 when stripe is not configured" do
    StripeService.stubs(:create_checkout_session).raises(StripeService::NotConfigured)

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly" },
      headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal "Los pagos todavía no están disponibles", json_response["error"]
  end

  test "returns 502 when stripe fails" do
    StripeService.stubs(:create_checkout_session).raises(Stripe::StripeError.new("boom"))

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly" },
      headers: player_auth_headers(@user)

    assert_response :bad_gateway
  end

  test "requires authentication" do
    post "/v2/payments/create-checkout-session", params: { planId: "premium_monthly" }

    assert_response :unauthorized
  end

  test "lists plans from StripeService without calling Stripe" do
    StripeService.expects(:create_checkout_session).never

    get "/v2/payments/plans", headers: player_auth_headers(@user)

    assert_response :success
    plan = json_response["plans"].find { |p| p["id"] == "premium_monthly" }
    assert_not_nil plan, "must expose premium_monthly"
    assert_equal "ENARM Premium Mensual", plan["name"]
    assert_equal 9900, plan["amount_cents"]
    assert_equal "mxn", plan["currency"]
    assert_equal "month", plan["interval"]
    assert_equal false, plan["tax_included"]
  end

  test "plans endpoint exposes every configured plan" do
    get "/v2/payments/plans", headers: player_auth_headers(@user)

    assert_response :success
    ids = json_response["plans"].map { |p| p["id"] }
    assert_equal StripeService::PLANS.keys, ids
  end

  test "plans endpoint requires authentication" do
    get "/v2/payments/plans"

    assert_response :unauthorized
  end
end
