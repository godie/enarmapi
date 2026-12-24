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
  # la escritura a used_at nulo, sin pago asincrono pendiente y a reserva ausente
  # o expirada.
  def self.reserve!(user_coupon:, token:, now: Time.current)
    UserCoupon.where(id: user_coupon.id, used_at: nil, payment_pending_at: nil)
              .where("reserved_at IS NULL OR reserved_at < ?", now - RESERVATION_TTL)
              .update_all(reserved_at: now, reservation_token: token) == 1
  end

  def self.record_checkout_session!(user_coupon:, token:, session_id:)
    UserCoupon.where(id: user_coupon.id, reservation_token: token, used_at: nil)
              .update_all(stripe_checkout_session_id: session_id) == 1
  end

  # Bloquea nuevas reservas mientras una sesion completada espera liquidacion
  # asincrona (payment_status != paid) hasta que liquide o falle.
  def self.mark_payment_pending!(user_coupon_id:, token: nil, session_id: nil, now: Time.current)
    updates = { payment_pending_at: now }
    updates[:reservation_token] = token if token.present?
    updates[:stripe_checkout_session_id] = session_id if session_id.present?

    UserCoupon.where(id: user_coupon_id, used_at: nil)
              .update_all(updates) == 1
  end

  def self.release!(user_coupon:, token: nil, session_id: nil, clear_session_id: true)
    scope = UserCoupon.where(id: user_coupon.id, used_at: nil)
    if token.present? && session_id.present?
      scope = scope.where("reservation_token = ? OR stripe_checkout_session_id = ?", token, session_id)
    elsif token.present?
      scope = scope.where(reservation_token: token)
    elsif session_id.present?
      scope = scope.where(stripe_checkout_session_id: session_id)
    else
      return 0
    end

    updates = { reserved_at: nil, reservation_token: nil, payment_pending_at: nil }
    updates[:stripe_checkout_session_id] = nil if clear_session_id
    scope.update_all(updates)
  end

  # Consume la asignacion de forma incondicional ante una liquidacion verificada
  # de Stripe; used_at nulo mantiene idempotentes los reintentos del webhook.
  def self.consume!(user_coupon_id:, token: nil)
    _ = token
    UserCoupon.where(id: user_coupon_id, used_at: nil)
              .update_all(
                used_at: Time.current,
                reserved_at: nil,
                reservation_token: nil,
                stripe_checkout_session_id: nil,
                payment_pending_at: nil
              ) == 1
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
