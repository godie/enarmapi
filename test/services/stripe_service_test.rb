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
    user_coupon.reload
    assert_not_nil user_coupon.reservation_token
    assert_equal "cs_disc", user_coupon.stripe_checkout_session_id
  end

  test "expires previous open checkout session before re-reserving after TTL" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "ENARM20EX", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_promotion_code_id: "promo_enarm20ex")
    user_coupon = @user.user_coupons.create!(
      coupon: coupon,
      reserved_at: 45.minutes.ago,
      reservation_token: "tok_old",
      stripe_checkout_session_id: "cs_old_open"
    )

    Stripe::Checkout::Session.expects(:expire).with("cs_old_open").returns(stub(id: "cs_old_open", status: "expired"))
    Stripe::Checkout::Session.expects(:create).returns(stub(url: "https://checkout.stripe.com/new", id: "cs_new"))

    session = StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly",
      success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
      coupon_code: "ENARM20EX"
    )

    assert_equal "cs_new", session.id
    user_coupon.reload
    assert_equal "cs_new", user_coupon.stripe_checkout_session_id
    assert_not_equal "tok_old", user_coupon.reservation_token
  end

  test "proceeds when expiring previous checkout session reports already expired" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "ENARM20AE", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_promotion_code_id: "promo_enarm20ae")
    user_coupon = @user.user_coupons.create!(
      coupon: coupon,
      reserved_at: 45.minutes.ago,
      reservation_token: "tok_old",
      stripe_checkout_session_id: "cs_already_expired"
    )

    Stripe::Checkout::Session.expects(:expire).with("cs_already_expired").raises(
      Stripe::InvalidRequestError.new("This Checkout Session is already expired.", nil)
    )
    Stripe::Checkout::Session.expects(:create).returns(stub(url: "https://checkout.stripe.com/new2", id: "cs_new2"))

    session = StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly",
      success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
      coupon_code: "ENARM20AE"
    )

    assert_equal "cs_new2", session.id
    assert_equal "cs_new2", user_coupon.reload.stripe_checkout_session_id
  end

  test "aborts new checkout session when previous session is already complete" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    coupon = Coupon.create!(code: "ENARM20CP", coupon_type: "percentage", expiration_date: 1.week.from_now,
                            percent_off: 20, stripe_promotion_code_id: "promo_enarm20cp")
    user_coupon = @user.user_coupons.create!(
      coupon: coupon,
      reserved_at: 45.minutes.ago,
      reservation_token: "tok_old",
      stripe_checkout_session_id: "cs_already_complete"
    )

    Stripe::Checkout::Session.expects(:expire).with("cs_already_complete").raises(
      Stripe::InvalidRequestError.new("This Checkout Session is already complete.", nil)
    )
    Stripe::Checkout::Session.expects(:create).never

    assert_raises(StripeService::InvalidCoupon) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly",
        success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko",
        coupon_code: "ENARM20CP"
      )
    end

    user_coupon.reload
    assert_not_nil user_coupon.payment_pending_at
    assert_equal "tok_old", user_coupon.reservation_token
    assert_equal "cs_already_complete", user_coupon.stripe_checkout_session_id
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
require "test_helper"

# Contrato de reserva atomica y consumo de asignaciones de cupon.
class CouponRedemptionServiceTest < ActiveSupport::TestCase
  fixtures :users

  setup do
    @user = users(:player_one)
    @coupon = Coupon.create!(code: "RESERVE20", coupon_type: "percentage",
                             expiration_date: 1.week.from_now, percent_off: 20,
                             stripe_coupon_id: "coupon_reserve20")
    @user_coupon = @user.user_coupons.create!(coupon: @coupon)
  end

  test "reserve! allows one active reservation at a time" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1")
    assert_not CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_2")
    assert_equal "tok_1", @user_coupon.reload.reservation_token
  end

  test "reserve! allows a new reservation once the previous TTL expired" do
    travel_to 2.days.ago do
      assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_old")
    end

    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_new")
    assert_equal "tok_new", @user_coupon.reload.reservation_token
  end

  test "reserve! refuses new reservations past TTL when payment_pending_at is set" do
    t0 = Time.current
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1", now: t0)
    assert CouponRedemptionService.mark_payment_pending!(
      user_coupon_id: @user_coupon.id, token: "tok_1", session_id: "cs_1", now: t0
    )

    assert_not CouponRedemptionService.reserve!(
      user_coupon: @user_coupon.reload, token: "tok_2", now: t0 + 2.hours
    )
    assert_equal "tok_1", @user_coupon.reload.reservation_token
  end

  test "consume! marks used_at unconditionally and is idempotent" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1")
    assert CouponRedemptionService.mark_payment_pending!(
      user_coupon_id: @user_coupon.id, token: "tok_1", session_id: "cs_1"
    )

    assert CouponRedemptionService.consume!(user_coupon_id: @user_coupon.id, token: "tok_other")
    @user_coupon.reload
    first_used_at = @user_coupon.used_at
    assert_not_nil first_used_at
    assert_nil @user_coupon.reserved_at
    assert_nil @user_coupon.reservation_token
    assert_nil @user_coupon.stripe_checkout_session_id
    assert_nil @user_coupon.payment_pending_at

    assert_not CouponRedemptionService.consume!(user_coupon_id: @user_coupon.id, token: "tok_1")
    assert_equal first_used_at, @user_coupon.reload.used_at
  end

  test "release! only clears the matching reservation" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1")
    CouponRedemptionService.release!(user_coupon: @user_coupon, token: "tok_other")
    assert_equal "tok_1", @user_coupon.reload.reservation_token

    CouponRedemptionService.release!(user_coupon: @user_coupon, token: "tok_1")
    assert_nil @user_coupon.reload.reservation_token
    assert_nil @user_coupon.reserved_at
  end

  test "validate rejects a mapped coupon without a positive local discount" do
    @coupon.update_columns(percent_off: nil, amount_off_cents: nil)
    result = CouponRedemptionService.validate(user: @user, code: "RESERVE20")

    assert_not result.valid?
    assert_equal :not_redeemable, result.reason
  end
end
