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
  # Margen sobre el minimo de 30 min de Stripe para expires_at; la reserva
  # local expira despues del vencimiento remoto para evitar relevos solapados.
  CHECKOUT_EXPIRES_IN = 35.minutes
  RESERVATION_TTL = 40.minutes
  MIN_RETRY_EXPIRY_WINDOW = 30.minutes

  def self.validate(user:, code:, plan_id: DEFAULT_PLAN_ID)
    new(user: user, code: code, plan_id: plan_id).validate
  end

  # Reserva atomica por asignacion: solo una operacion viva a la vez. No
  # sustituye una sesion ya creada: hace falta un evento terminal sin cobro
  # que la libere antes de abrir otra generacion.
  def self.reserve!(user_coupon:, token:, now: Time.current, checkout_params: nil)
    attrs = { reserved_at: now, reservation_token: token }
    attrs[:checkout_params] = checkout_params if checkout_params
    UserCoupon.where(id: user_coupon.id, used_at: nil, payment_pending_at: nil,
                     stripe_checkout_session_id: nil)
              .where("reserved_at IS NULL OR reserved_at < ?", now - RESERVATION_TTL)
              .update_all(attrs) == 1
  end

  # Confirma el id de sesion de la generacion actual; si ya estaba vinculada a
  # esa misma sesion, el reintento es idempotente.
  def self.record_checkout_session!(user_coupon:, token:, session_id:)
    scope = UserCoupon.where(id: user_coupon.id, reservation_token: token, used_at: nil)
    return true if scope.where(stripe_checkout_session_id: session_id).exists?

    scope.where(stripe_checkout_session_id: nil, payment_pending_at: nil)
         .update_all(stripe_checkout_session_id: session_id) == 1
  end

  # Bloquea nuevas reservas mientras una sesion completada espera liquidacion
  # asincrona; exige la generacion exacta (token + sesion).
  def self.mark_payment_pending!(user_coupon_id:, token:, session_id:, now: Time.current)
    return false if token.blank? || session_id.blank?

    UserCoupon.where(id: user_coupon_id, used_at: nil,
                     reservation_token: token, stripe_checkout_session_id: session_id)
              .update_all(payment_pending_at: now) == 1
  end

  # Solo libera la generacion actual; un evento tardio de una generacion anterior
  # no puede limpiar una reserva nueva.
  def self.release!(user_coupon:, token:, session_id: nil)
    return false if token.blank?

    scope = UserCoupon.where(id: user_coupon.id, used_at: nil, reservation_token: token)
    scope = scope.where(stripe_checkout_session_id: session_id) if session_id.present?
    scope.update_all(reserved_at: nil, reservation_token: nil, checkout_params: nil,
                     stripe_checkout_session_id: nil, payment_pending_at: nil) == 1
  end

  # Una liquidacion verificada que no pudo consumirse deja la asignacion
  # bloqueada para conciliacion, sin consumirla ni permitir nuevas reservas.
  def self.flag_reconciliation_needed!(user_coupon_id:, now: Time.current)
    UserCoupon.where(id: user_coupon_id, used_at: nil, payment_pending_at: nil)
              .update_all(payment_pending_at: now) == 1
  end

  # Consume solo si la liquidacion corresponde a la sesion y generacion activas;
  # used_at nulo mantiene idempotentes los reintentos del mismo evento.
  def self.consume!(user_coupon_id:, token:, session_id: nil)
    return false if token.blank?

    scope = UserCoupon.where(id: user_coupon_id, used_at: nil, reservation_token: token)
    scope = scope.where(stripe_checkout_session_id: session_id) if session_id.present?
    scope.update_all(used_at: Time.current, reserved_at: nil, reservation_token: nil, checkout_params: nil,
                     stripe_checkout_session_id: nil, payment_pending_at: nil) == 1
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
