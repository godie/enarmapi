class CouponRedemptionService
  Result = Struct.new(
    :valid?,
    :error,
    :reason,
    :user_coupon,
    :coupon,
    :plan_id,
    :subtotal_cents,
    :discount_cents,
    :total_cents,
    :currency,
    :interval,
    :stripe_discount,
    keyword_init: true
  )

  DEFAULT_PLAN_ID = "premium_monthly".freeze
  RESERVATION_TTL = 30.minutes

  def self.validate(user:, code:, plan_id: DEFAULT_PLAN_ID)
    new(user: user, code: code, plan_id: plan_id).validate
  end

  # Reserva atomica por asignacion: solo una sesion viva a la vez. Condiciona
  # la escritura a used_at nulo y a reserva ausente o expirada.
  def self.reserve!(user_coupon:, token:, now: Time.current)
    UserCoupon.where(id: user_coupon.id, used_at: nil)
              .where("reserved_at IS NULL OR reserved_at < ?", now - RESERVATION_TTL)
              .update_all(reserved_at: now, reservation_token: token) == 1
  end

  def self.release!(user_coupon:, token:)
    UserCoupon.where(id: user_coupon.id, reservation_token: token, used_at: nil)
              .update_all(reserved_at: nil, reservation_token: nil)
  end

  # Consume la asignacion solo si la sesion que liquido corresponde a la reserva
  # activa; el cambio condicional hace idempotentes los reintentos del webhook.
  def self.consume!(user_coupon_id:, token:)
    UserCoupon.where(id: user_coupon_id, reservation_token: token, used_at: nil)
              .update_all(used_at: Time.current, reserved_at: nil, reservation_token: nil) == 1
  end

  def initialize(user:, code:, plan_id: DEFAULT_PLAN_ID)
    @user = user
    @normalized_code = code.to_s.strip
    @plan_id = plan_id.presence || DEFAULT_PLAN_ID
  end

  def validate
    plan = StripeService::PLANS[@plan_id]
    return failure(:unknown_plan, "Plan desconocido") unless plan

    if @normalized_code.blank?
      return failure(:blank, "Ingresa un código de cupón")
    end

    coupon = Coupon.find_by_normalized_code(@normalized_code)
    user_coupon = coupon && @user.user_coupons.find_by(coupon_id: coupon.id)
    unless user_coupon
      return failure(:not_found, "Cupón inválido o no disponible para tu cuenta")
    end

    if user_coupon.used_at.present?
      return failure(:already_used, "Este cupón ya fue utilizado")
    end

    if coupon.expired?
      return failure(:expired, "Este cupón ha expirado")
    end

    stripe_discount = coupon.stripe_discount_param
    unless stripe_discount
      return failure(:not_redeemable, "Este cupón no está disponible para pagos en línea")
    end

    subtotal_cents = plan[:amount_cents]
    discount_cents = coupon.discount_amount_cents_for(subtotal_cents)
    return failure(:not_redeemable, "Este cupón no tiene un descuento local válido") if discount_cents <= 0

    total_cents = [ subtotal_cents - discount_cents, 0 ].max

    Result.new(
      valid?: true,
      user_coupon: user_coupon,
      coupon: coupon,
      plan_id: @plan_id,
      subtotal_cents: subtotal_cents,
      discount_cents: discount_cents,
      total_cents: total_cents,
      currency: plan[:currency],
      interval: plan[:interval],
      stripe_discount: stripe_discount
    )
  end

  private

  def failure(reason, error)
    Result.new(valid?: false, reason: reason, error: error)
  end
end
