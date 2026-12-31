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

  test "billing portal session requires authentication" do
    post "/v2/payments/billing-portal-session"

    assert_response :unauthorized
  end

  test "billing portal session returns 503 when stripe flag is OFF" do
    ENV.delete("FEATURE_STRIPE")
    StripeService.expects(:create_billing_portal_session).never

    post "/v2/payments/billing-portal-session", headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end

  test "billing portal session returns 404 when user has no stripe_customer_id" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_no_cust", stripe_customer_id: nil
    )
    StripeService.expects(:create_billing_portal_session).never

    post "/v2/payments/billing-portal-session", headers: player_auth_headers(@user)

    assert_response :not_found
    assert_match(/cuenta de facturación/i, json_response["error"])
  end

  test "billing portal session creates session for prioritized subscription customer_id with /suscripcion return_url" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "canceled",
      stripe_subscription_id: "sub_old_portal", stripe_customer_id: "cus_old",
      created_at: 2.days.ago
    )
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_due_portal", stripe_customer_id: "cus_due",
      created_at: 1.day.ago
    )

    portal_session = mock(url: "https://billing.stripe.com/p/session/bps_test_1")
    StripeService.expects(:create_billing_portal_session).with(
      customer_id: "cus_due",
      return_url: "#{FrontendUrl::DEFAULT_ORIGIN}/suscripcion"
    ).returns(portal_session)

    post "/v2/payments/billing-portal-session", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal({ "url" => "https://billing.stripe.com/p/session/bps_test_1" }, json_response)
    assert_not_includes response.body, "cus_due"
  end

  test "billing portal session returns 503 when APP_URL is invalid without calling Stripe" do
    original_app_url = ENV["APP_URL"]
    ENV["APP_URL"] = "https://user:pass@enarm.test?foo=bar"
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_bad_origin", stripe_customer_id: "cus_bad_origin"
    )
    StripeService.expects(:create_billing_portal_session).never

    post "/v2/payments/billing-portal-session", headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal ApplicationController::FRONTEND_ORIGIN_UNAVAILABLE_ERROR, json_response["error"]
  ensure
    if original_app_url.nil?
      ENV.delete("APP_URL")
    else
      ENV["APP_URL"] = original_app_url
    end
  end

  test "billing portal session returns 400 when StripeService rejects an invalid redirect url" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_invalid_redirect_portal", stripe_customer_id: "cus_invalid_redirect_portal"
    )
    StripeService.stubs(:create_billing_portal_session).raises(StripeService::InvalidRedirectUrl)

    post "/v2/payments/billing-portal-session", headers: player_auth_headers(@user)

    assert_response :bad_request
    assert_equal "URL de redirección inválida", json_response["error"]
  end

  test "billing portal session returns 503 when stripe is not configured" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_not_configured_portal", stripe_customer_id: "cus_not_configured_portal"
    )
    StripeService.stubs(:create_billing_portal_session).raises(StripeService::NotConfigured)

    post "/v2/payments/billing-portal-session", headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal "Los pagos todavía no están disponibles", json_response["error"]
    assert_equal false, json_response["available"]
  end

  test "billing portal session returns 502 without leaking Stripe error details on StripeError" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_err_portal", stripe_customer_id: "cus_secret_999"
    )
    StripeService.stubs(:create_billing_portal_session).raises(Stripe::StripeError.new("raw cus_secret_999 failure"))

    post "/v2/payments/billing-portal-session", headers: player_auth_headers(@user)

    assert_response :bad_gateway
    assert_equal "No se pudo abrir el portal de facturación", json_response["error"]
    assert_not_includes response.body, "cus_secret_999"
  end

  test "invoices requires authentication" do
    get "/v2/payments/invoices"

    assert_response :unauthorized
  end

  test "invoices returns 503 when stripe flag is OFF" do
    ENV.delete("FEATURE_STRIPE")
    StripeService.expects(:list_invoices).never

    get "/v2/payments/invoices", headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end

  test "invoices returns empty list when user has no stripe_customer_id" do
    StripeService.expects(:list_invoices).never

    get "/v2/payments/invoices", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal({ "invoices" => [] }, json_response)
  end

  test "invoices returns sanitized list capped at 12 without exposing stripe_customer_id" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "past_due",
      stripe_subscription_id: "sub_inv_1", stripe_customer_id: "cus_inv_secret"
    )
    created_ts = Time.utc(2026, 12, 15, 12, 0, 0).to_i
    raw_invoices = [
      stub(
        id: "in_open_1",
        number: "INV-0002",
        status: "open",
        amount_paid: 0,
        amount_due: 9900,
        currency: "mxn",
        created: created_ts,
        hosted_invoice_url: "https://invoice.stripe.com/i/acct_1/in_open_1",
        invoice_pdf: "https://pay.stripe.com/invoice/in_open_1/pdf",
        customer: "cus_inv_secret"
      ),
      stub(
        id: "in_paid_1",
        number: "INV-0001",
        status: "paid",
        amount_paid: 9900,
        amount_due: 9900,
        currency: "mxn",
        created: created_ts - 30.days.to_i,
        hosted_invoice_url: "https://invoice.stripe.com/i/acct_1/in_paid_1",
        invoice_pdf: "https://pay.stripe.com/invoice/in_paid_1/pdf",
        customer: "cus_inv_secret"
      )
    ]

    StripeService.expects(:list_invoices).with(customer_id: "cus_inv_secret", limit: 12).returns(stub(data: raw_invoices))

    get "/v2/payments/invoices", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal 2, json_response["invoices"].length
    first = json_response["invoices"].first
    assert_equal "in_open_1", first["id"]
    assert_equal "INV-0002", first["number"]
    assert_equal "open", first["status"]
    assert_equal 0, first["amount_paid_cents"]
    assert_equal 9900, first["amount_due_cents"]
    assert_equal "mxn", first["currency"]
    assert_equal "2026-12-15T12:00:00Z", first["created_at"]
    assert_equal "https://invoice.stripe.com/i/acct_1/in_open_1", first["hosted_invoice_url"]
    assert_equal "https://pay.stripe.com/invoice/in_open_1/pdf", first["invoice_pdf"]
    assert_nil first["customer"]
    assert_not_includes response.body, "cus_inv_secret"
  end

  test "invoices merges newest first across every customer linked to the user's subscriptions" do
    newer_customer = "cus_multi_new"
    older_customer = "cus_multi_old"
    Subscription.create!(user: @user, plan: "premium_monthly", status: "active",
                         stripe_subscription_id: "sub_multi_new", stripe_customer_id: newer_customer)
    Subscription.create!(user: @user, plan: "premium_monthly", status: "canceled",
                         stripe_subscription_id: "sub_multi_old", stripe_customer_id: older_customer)
    Subscription.create!(user: @user, plan: "premium_monthly", status: "incomplete",
                         stripe_subscription_id: "sub_multi_dup", stripe_customer_id: older_customer)
    Subscription.create!(user: users(:player_two), plan: "premium_monthly", status: "active",
                         stripe_subscription_id: "sub_multi_other", stripe_customer_id: "cus_multi_other")

    now = Time.utc(2026, 12, 15, 12, 0, 0).to_i
    invoice_for = lambda do |id, created|
      stub(
        id: id, number: id, status: "paid", amount_paid: 9900, amount_due: 9900,
        currency: "mxn", created: created,
        hosted_invoice_url: "https://invoice.stripe.com/#{id}",
        invoice_pdf: "https://pay.stripe.com/#{id}/pdf",
        customer: "cus_multi_hidden"
      )
    end
    StripeService.expects(:list_invoices).with(customer_id: newer_customer, limit: 12)
      .returns(stub(data: [ invoice_for.call("in_new_1", now), invoice_for.call("in_new_2", now - 10.days.to_i) ]))
    StripeService.expects(:list_invoices).with(customer_id: older_customer, limit: 12)
      .returns(stub(data: [ invoice_for.call("in_old_1", now - 5.days.to_i) ]))

    get "/v2/payments/invoices", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal [ "in_new_1", "in_old_1", "in_new_2" ], json_response["invoices"].map { |invoice| invoice["id"] }
    assert_not_includes response.body, "cus_multi_new"
    assert_not_includes response.body, "cus_multi_old"
    assert_not_includes response.body, "cus_multi_other"
  end

  test "invoices returns 503 when stripe is not configured" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_inv_not_configured", stripe_customer_id: "cus_inv_not_configured"
    )
    StripeService.stubs(:list_invoices).raises(StripeService::NotConfigured)

    get "/v2/payments/invoices", headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal "Los pagos todavía no están disponibles", json_response["error"]
    assert_equal false, json_response["available"]
  end

  test "invoices returns 502 on StripeError without leaking raw error" do
    Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_inv_err", stripe_customer_id: "cus_inv_err"
    )
    StripeService.stubs(:list_invoices).raises(Stripe::StripeError.new("raw cus_inv_err failure"))

    get "/v2/payments/invoices", headers: player_auth_headers(@user)

    assert_response :bad_gateway
    assert_equal "No se pudo cargar el historial de facturas", json_response["error"]
    assert_not_includes response.body, "cus_inv_err"
  end

  test "raw provider exception message never reaches logs or the client response" do
    marker = "SENSITIVE-STRIPE-MARKER-7F3"
    StripeService.stubs(:create_checkout_session).raises(Stripe::StripeError.new("provider said: #{marker}"))
    logged = []
    Rails.logger.stubs(:error).with { |message| logged << message.to_s; true }

    post "/v2/payments/create-checkout-session",
      params: { planId: "premium_monthly" },
      headers: player_auth_headers(@user),
      as: :json

    assert_response :bad_gateway
    assert_equal "No se pudo iniciar el pago", json_response["error"]
    refute_includes @response.body, marker
    refute_includes logged.join, marker
    assert_includes logged.join, "create_checkout_session"
  end
end
