require "test_helper"

class StripeServiceTest < ActiveSupport::TestCase
  fixtures :users

  setup do
    @user = users(:player_one)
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

  test "applies Stripe discounts and user_coupon_id metadata without allow_promotion_codes when valid coupon_code is provided" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(
      code: "ENARM20",
      coupon_type: "percentage",
      expiration_date: 1.week.from_now,
      percent_off: 20,
      stripe_promotion_code_id: "promo_enarm20"
    )
    user_coupon = @user.user_coupons.create!(coupon: coupon)

    Stripe::Checkout::Session.expects(:create).with { |params, opts|
      params[:discounts] == [ { promotion_code: "promo_enarm20" } ] &&
        !params.key?(:allow_promotion_codes) &&
        params[:expires_at].present? &&
        params[:metadata]["user_coupon_id"] == user_coupon.id.to_s &&
        params[:metadata]["coupon_code"] == "ENARM20" &&
        params[:metadata]["reservation_token"].present? &&
        params[:subscription_data][:metadata]["reservation_token"] == params[:metadata]["reservation_token"] &&
        opts[:idempotency_key] == "coupon-#{user_coupon.id}-#{params[:metadata]["reservation_token"]}"
    }.returns(stub(url: "https://checkout.stripe.com/disc", id: "cs_disc"))

    session = StripeService.create_checkout_session(
      user: @user,
      plan_id: "premium_monthly",
      success_url: "https://enarm.test/ok",
      cancel_url: "https://enarm.test/ko",
      coupon_code: "enarm20"
    )

    assert_equal "https://checkout.stripe.com/disc", session.url
    assert_not_nil user_coupon.reload.reservation_token
  end

  test "does not create a second live checkout for a reserved coupon" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "ENARM20B", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_promotion_code_id: "promo_enarm20b")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    assert CouponRedemptionService.reserve!(user_coupon: user_coupon, token: "tok_other")
    Stripe::Checkout::Session.expects(:create).never

    assert_raises(StripeService::InvalidCoupon) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
        coupon_code: "ENARM20B"
      )
    end
  end

  test "releases the coupon reservation when Stripe checkout creation fails" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "ENARM20C", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_promotion_code_id: "promo_enarm20c")
    user_coupon = @user.user_coupons.create!(coupon: coupon)
    Stripe::Checkout::Session.expects(:create).raises(Stripe::StripeError.new("provider error"))

    assert_raises(Stripe::StripeError) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
        coupon_code: "ENARM20C"
      )
    end
    user_coupon.reload
    assert_nil user_coupon.reserved_at
    assert_nil user_coupon.reservation_token
  end

  test "raises InvalidCoupon without calling Stripe when coupon_code is invalid or expired" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    Stripe::Checkout::Session.expects(:create).never

    assert_raises(StripeService::InvalidCoupon) do
      StripeService.create_checkout_session(
        user: @user,
        plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok",
        cancel_url: "https://enarm.test/ko",
        coupon_code: "NOEXISTE"
      )
    end
  end
end
