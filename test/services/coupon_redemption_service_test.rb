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

  test "consume! requires the active reservation and is idempotent" do
    assert CouponRedemptionService.reserve!(user_coupon: @user_coupon, token: "tok_1")
    assert_not CouponRedemptionService.consume!(user_coupon_id: @user_coupon.id, token: "tok_wrong")
    assert_nil @user_coupon.reload.used_at

    assert CouponRedemptionService.consume!(user_coupon_id: @user_coupon.id, token: "tok_1")
    first_used_at = @user_coupon.reload.used_at
    assert_not_nil first_used_at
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
