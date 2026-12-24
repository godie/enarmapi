require "test_helper"

class V2CouponsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users
  setup do
    @previous_stripe_flag = ENV["FEATURE_STRIPE"]
    @previous_coupons_flag = ENV["FEATURE_COUPONS"]
    ENV["FEATURE_STRIPE"] = "true"
    ENV["FEATURE_COUPONS"] = "true"
    @user = users(:player_one)
    @coupon1 = Coupon.create!(
      code: "DESC10",
      coupon_type: "percentage",
      expiration_date: 1.day.from_now,
      description: "10% off",
      percent_off: 10,
      stripe_promotion_code_id: "promo_desc10"
    )
    @coupon2 = Coupon.create!(
      code: "FREE",
      coupon_type: "fixed",
      expiration_date: 1.day.from_now,
      description: "Free",
      amount_off_cents: 9900,
      stripe_coupon_id: "coupon_free"
    )
    @user.user_coupons.create!(coupon: @coupon1)
    @user.user_coupons.create!(coupon: @coupon2, used_at: Time.current)
  end

  teardown do
    ENV["FEATURE_STRIPE"] = @previous_stripe_flag
    ENV["FEATURE_COUPONS"] = @previous_coupons_flag
  end

  test "validate is unavailable when the coupons flag is OFF even with stripe ON" do
    ENV.delete("FEATURE_COUPONS")

    post "/v2/coupons/validate", params: { code: "DESC10" }, headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end

  test "should get me coupons" do
    get "/v2/coupons/me", headers: player_auth_headers(@user)
    assert_response :success

    data = json_response
    assert_equal 1, data["active"].size
    assert_equal 1, data["used"].size
    assert_equal "DESC10", data["active"].first["code"]
    assert_equal 10.0, data["active"].first["percent_off"]
    assert_equal true, data["active"].first["redeemable"]
    assert_equal "FREE", data["used"].first["code"]
    assert_equal false, data["used"].first["redeemable"]
  end

  test "should fail if not authenticated" do
    get "/v2/coupons/me"
    assert_response :unauthorized
  end

  test "validate returns discount preview for an active redeemable coupon" do
    post "/v2/coupons/validate",
      params: { code: " desc10 ", plan_id: "premium_monthly" },
      headers: player_auth_headers(@user)

    assert_response :success
    data = json_response
    assert_equal true, data["valid"]
    assert_equal "DESC10", data["coupon"]["code"]
    assert_equal 9900, data["preview"]["subtotal_cents"]
    assert_equal 990, data["preview"]["discount_cents"]
    assert_equal 8910, data["preview"]["total_cents"]
    assert_equal "mxn", data["preview"]["currency"]
    assert_equal "month", data["preview"]["interval"]
    assert_equal true, data["preview"]["estimated"]
    assert_not_empty data["preview"]["note"]
  end

  test "validate rejects already used coupon" do
    post "/v2/coupons/validate",
      params: { code: "FREE" },
      headers: player_auth_headers(@user)

    assert_response :unprocessable_content
    assert_equal false, json_response["valid"]
    assert_equal "already_used", json_response["reason"]
    assert_equal "Este cupón ya fue utilizado", json_response["error"]
  end

  test "validate rejects expired coupon" do
    expired = Coupon.create!(
      code: "OLD20",
      coupon_type: "percentage",
      expiration_date: 1.day.ago,
      description: "Expired",
      percent_off: 20,
      stripe_promotion_code_id: "promo_old20"
    )
    @user.user_coupons.create!(coupon: expired)

    post "/v2/coupons/validate",
      params: { code: "OLD20" },
      headers: player_auth_headers(@user)

    assert_response :unprocessable_content
    assert_equal false, json_response["valid"]
    assert_equal "expired", json_response["reason"]
    assert_equal "Este cupón ha expirado", json_response["error"]
  end

  test "validate rejects unassigned or unknown coupon" do
    other = Coupon.create!(
      code: "OTHER20",
      coupon_type: "percentage",
      expiration_date: 1.day.from_now,
      percent_off: 20,
      stripe_promotion_code_id: "promo_other20"
    )
    users(:player_two).user_coupons.create!(coupon: other)

    post "/v2/coupons/validate",
      params: { code: "OTHER20" },
      headers: player_auth_headers(@user)

    assert_response :unprocessable_content
    assert_equal "not_found", json_response["reason"]
  end

  test "validate rejects coupon without Stripe discount mapping" do
    unmapped = Coupon.create!(
      code: "LOCALONLY",
      coupon_type: "percentage",
      expiration_date: 1.day.from_now,
      percent_off: 15
    )
    @user.user_coupons.create!(coupon: unmapped)

    post "/v2/coupons/validate",
      params: { code: "LOCALONLY" },
      headers: player_auth_headers(@user)

    assert_response :unprocessable_content
    assert_equal "not_redeemable", json_response["reason"]
  end

  test "validate requires authentication" do
    post "/v2/coupons/validate", params: { code: "DESC10" }
    assert_response :unauthorized
  end
end
