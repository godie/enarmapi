require "test_helper"

class CouponTest < ActiveSupport::TestCase
  test "stripe_discount_param prioritizes stripe_promotion_code_id over stripe_coupon_id" do
    coupon = Coupon.new(
      code: "BOTH20",
      coupon_type: "percentage",
      expiration_date: 1.week.from_now,
      percent_off: 20,
      stripe_promotion_code_id: "promo_123",
      stripe_coupon_id: "coupon_123"
    )

    assert_equal({ promotion_code: "promo_123" }, coupon.stripe_discount_param)
    assert coupon.stripe_redeemable?
  end

  test "stripe_discount_param falls back to stripe_coupon_id when promotion code is absent" do
    coupon = Coupon.new(
      code: "COUP20",
      coupon_type: "percentage",
      expiration_date: 1.week.from_now,
      percent_off: 20,
      stripe_coupon_id: "coupon_456"
    )

    assert_equal({ coupon: "coupon_456" }, coupon.stripe_discount_param)
    assert coupon.stripe_redeemable?
  end

  test "stripe_redeemable? is false without stripe identifiers" do
    coupon = Coupon.new(code: "LOCAL", coupon_type: "percentage", expiration_date: 1.week.from_now)
    assert_nil coupon.stripe_discount_param
    assert_not coupon.stripe_redeemable?
  end

  test "discount_amount_cents_for computes percentage and fixed discounts clamped to subtotal" do
    pct = Coupon.new(code: "ENARM20", coupon_type: "percentage", expiration_date: 1.week.from_now, percent_off: 20)
    assert_equal 1980, pct.discount_amount_cents_for(9900)

    fixed = Coupon.new(code: "MINUS50", coupon_type: "fixed", expiration_date: 1.week.from_now, amount_off_cents: 5000)
    assert_equal 5000, fixed.discount_amount_cents_for(9900)

    over = Coupon.new(code: "FREEALL", coupon_type: "fixed", expiration_date: 1.week.from_now, amount_off_cents: 15000)
    assert_equal 9900, over.discount_amount_cents_for(9900)

    none = Coupon.new(code: "NONE", coupon_type: "percentage", expiration_date: 1.week.from_now)
    assert_equal 0, none.discount_amount_cents_for(9900)
  end

  test "a redeemable coupon requires a local discount amount for the preview" do
    coupon = Coupon.new(code: "MAPPED", coupon_type: "percentage", expiration_date: 1.week.from_now,
                        stripe_coupon_id: "coupon_no_amount")
    assert_not coupon.valid?
    assert_includes coupon.errors[:base], "un cupón habilitado para pagos requiere un descuento local"
  end

  test "validates percent_off and amount_off_cents bounds" do
    bad_pct = Coupon.new(code: "BADPCT", coupon_type: "percentage", expiration_date: 1.week.from_now, percent_off: 150)
    assert_not bad_pct.valid?

    bad_amt = Coupon.new(code: "BADAMT", coupon_type: "fixed", expiration_date: 1.week.from_now, amount_off_cents: 0)
    assert_not bad_amt.valid?
  end
end
