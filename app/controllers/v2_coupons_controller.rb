class V2CouponsController < ApplicationController
  before_action :authenticate_user!
  before_action :require_coupons_enabled!, only: [ :validate ]

  def me
    active_coupons = Current.user.coupons.merge(UserCoupon.active)
    used_coupons = Current.user.coupons.merge(UserCoupon.used)

    render json: {
      active: active_coupons.map { |c| format_coupon(c, false) },
      used: used_coupons.map { |c| format_coupon(c, true) }
    }
  end

  def validate
    code = params[:code].presence || params[:couponCode].presence || params[:coupon_code].presence
    plan_id = params[:plan_id].presence || params[:planId].presence || CouponRedemptionService::DEFAULT_PLAN_ID

    result = CouponRedemptionService.validate(user: Current.user, code: code, plan_id: plan_id)

    unless result.valid?
      status = result.reason == :unknown_plan ? :bad_request : :unprocessable_content
      return render json: { valid: false, error: result.error, reason: result.reason }, status: status
    end

    render json: {
      valid: true,
      coupon: format_coupon(result.coupon, false),
      preview: {
        plan_id: result.plan_id,
        subtotal_cents: result.subtotal_cents,
        discount_cents: result.discount_cents,
        total_cents: result.total_cents,
        currency: result.currency,
        interval: result.interval,
        estimated: true,
        note: "El importe final y la duración los determina Stripe según el precio y el descuento configurados."
      }
    }, status: :ok
  end

  private

  # Cupones quedan ocultos tras su propia bandera ('coupons', default OFF),
  # independiente de la bandera de pagos ('stripe').
  def require_coupons_enabled!
    return if FeatureFlags.enabled?(FeatureFlags::COUPONS, user: Current.user)

    render json: { error: "Los cupones todavía no están disponibles", available: false }, status: :service_unavailable
  end

  def format_coupon(coupon, used)
    {
      id: coupon.id,
      code: coupon.code,
      description: coupon.description,
      expiration_date: coupon.expiration_date,
      coupon_type: coupon.coupon_type,
      percent_off: coupon.percent_off&.to_f,
      amount_off_cents: coupon.amount_off_cents,
      redeemable: coupon.stripe_redeemable? && !used && !coupon.expired?,
      used: used,
      expired: coupon.expired?
    }
  end
end
