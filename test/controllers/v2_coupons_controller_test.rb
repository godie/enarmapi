require "test_helper"

# Cupones oscuros tras la bandera 'coupons' (default OFF).
class V2CouponsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users
  setup do
    @previous_stripe_flag = ENV["FEATURE_STRIPE"]
    ENV["FEATURE_STRIPE"] = "true"
    @user = users(:player_one)
    @coupon = Coupon.create!(
      code: "DESC10", coupon_type: "percentage", expiration_date: 1.day.from_now,
      description: "10% off", percent_off: 10, stripe_promotion_code_id: "promo_desc10"
    )
    @used_coupon = Coupon.create!(
      code: "FREE", coupon_type: "fixed", expiration_date: 1.day.from_now,
      description: "Free", amount_off_cents: 9900, stripe_coupon_id: "coupon_free"
    )
    @user.user_coupons.create!(coupon: @coupon)
    @user.user_coupons.create!(coupon: @used_coupon, used_at: Time.current)
  end

  teardown do
    ENV["FEATURE_STRIPE"] = @previous_stripe_flag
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

  test "validate is rejected while the coupons flag is OFF" do
    post "/v2/coupons/validate", params: { code: "DESC10" }, headers: player_auth_headers(@user)

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end
end
