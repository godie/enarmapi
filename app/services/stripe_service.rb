require "stripe"

# Integracion con Stripe. La cuenta es de Mexico: las tarjetas mexicanas
# (Visa/Mastercard/Amex) se cobran en MXN, ver https://stripe.com/mx/pricing
class StripeService
  class NotConfigured < StandardError; end
  class UnknownPlan < StandardError; end
  class InvalidRedirectUrl < StandardError; end
  class InvalidCoupon < StandardError; end

  DEFAULT_APP_URL = FrontendUrl::DEFAULT_ORIGIN

  # Precios del servidor: el cliente nunca manda el monto.
  PLANS = {
    "premium_monthly" => {
      name: "ENARM Premium Mensual",
      amount_cents: 9900,
      currency: "mxn",
      interval: "month",
      # No hay regla de IVA en el proyecto: el monto es lo que cobra Stripe.
      tax_included: false,
      price_env: "STRIPE_PRICE_PREMIUM_MONTHLY"
    }
  }.freeze

  class << self
    def secret_key
      ENV["STRIPE_SECRET_KEY"].presence
    end

    def webhook_secret
      ENV["STRIPE_WEBHOOK_SECRET"].presence
    end

    # Origen base del frontend validado por FrontendUrl.origin! (HTTPS en producción;
    # HTTP solo hacia loopback en development/test; sin ruta, query, fragmento ni
    # credenciales). Si falta o está en blanco usa DEFAULT_APP_URL; si es inválido
    # lanza FrontendUrl::InvalidOrigin.
    def app_url
      FrontendUrl.origin!
    end

    def configured?
      secret_key.present?
    end

    def create_checkout_session(user:, plan_id:, success_url:, cancel_url:, coupon_code: nil)
      plan = PLANS.fetch(plan_id) { raise UnknownPlan, "Plan desconocido: #{plan_id}" }
      raise NotConfigured, "STRIPE_SECRET_KEY no configurada" unless configured?

      validated_success_url = validate_redirect_url!(success_url)
      validated_cancel_url = validate_redirect_url!(cancel_url)

      coupon_result = if coupon_code.present?
        raise InvalidCoupon, "Los cupones todavía no están disponibles" unless FeatureFlags.enabled?(FeatureFlags::COUPONS, user: user)

        result = CouponRedemptionService.validate(user: user, code: coupon_code, plan_id: plan_id)
        raise InvalidCoupon, result.error unless result.valid?

        result
      end

      metadata = metadata_for(user, plan_id, coupon_result: coupon_result)

      Stripe.api_key = secret_key
      params = {
        mode: "subscription",
        line_items: [ line_item_for(plan) ],
        success_url: validated_success_url,
        cancel_url: validated_cancel_url,
        client_reference_id: user.id.to_s,
        metadata: metadata,
        subscription_data: { metadata: metadata }
      }
      params[:customer_email] = user.email if user.email.present?

      # No se habilita la entrada libre de codigos promocionales: solo
      # descuentos vinculados a una asignacion local verificada.
      reservation_token = nil
      previous_session_id = nil
      previous_token = nil
      if coupon_result
        previous_session_id = coupon_result.user_coupon.stripe_checkout_session_id
        previous_token = coupon_result.user_coupon.reservation_token
        reservation_token = SecureRandom.hex(16)
        unless CouponRedemptionService.reserve!(user_coupon: coupon_result.user_coupon, token: reservation_token)
          raise InvalidCoupon, "Este cupón ya tiene un pago en curso"
        end

        expires_at = (Time.current + CouponRedemptionService::RESERVATION_TTL).to_i
        metadata["reservation_token"] = reservation_token
        params[:subscription_data][:metadata] = metadata
        params[:discounts] = [ coupon_result.stripe_discount ]
        params[:expires_at] = expires_at
      end

      keep_previous_session_id = previous_session_id.present?
      lock_restored = false
      begin
        if coupon_result && previous_session_id.present?
          expire_previous_checkout_session!(
            previous_session_id,
            user_coupon: coupon_result.user_coupon,
            previous_token: previous_token
          )
          CouponRedemptionService.record_checkout_session!(
            user_coupon: coupon_result.user_coupon,
            token: reservation_token,
            session_id: nil
          )
          keep_previous_session_id = false
        end

        session = if reservation_token
          idempotency_key = "coupon-#{coupon_result.user_coupon.id}-#{reservation_token}"
          Stripe::Checkout::Session.create(params, { idempotency_key: idempotency_key })
        else
          Stripe::Checkout::Session.create(params)
        end

        if coupon_result && session.respond_to?(:id) && session.id.present?
          CouponRedemptionService.record_checkout_session!(
            user_coupon: coupon_result.user_coupon,
            token: reservation_token,
            session_id: session.id
          )
        end

        session
      rescue InvalidCoupon
        lock_restored = true
        raise
      rescue StandardError
        if coupon_result && !lock_restored
          CouponRedemptionService.release!(
            user_coupon: coupon_result.user_coupon,
            token: reservation_token,
            clear_session_id: !keep_previous_session_id
          )
        end
        raise
      end
    end

    def cancel_subscription_at_period_end(stripe_subscription_id)
      raise NotConfigured, "STRIPE_SECRET_KEY no configurada" unless configured?

      Stripe.api_key = secret_key
      Stripe::Subscription.update(stripe_subscription_id, { cancel_at_period_end: true })
    end

    def plan_price(plan_id)
      plan = PLANS[plan_id]
      plan && { amount_cents: plan[:amount_cents], currency: plan[:currency] }
    end

    # Monto en la unidad mayor (para mostrar). 0 si el plan no existe.
    def plan_amount(plan_id)
      (PLANS.dig(plan_id, :amount_cents) || 0) / 100.0
    end

    private

    # Con price id configurado se reutiliza el Price de Stripe (recomendado en
    # produccion). Sin el, se crea un Price inline por cada checkout.
    def line_item_for(plan)
      price_id = ENV[plan[:price_env]].presence
      return { price: price_id, quantity: 1 } if price_id

      {
        price_data: {
          currency: plan[:currency],
          unit_amount: plan[:amount_cents],
          recurring: { interval: plan[:interval] },
          product_data: { name: plan[:name] }
        },
        quantity: 1
      }
    end

    def metadata_for(user, plan_id, coupon_result: nil)
      metadata = { "user_id" => user.id.to_s, "plan" => plan_id }
      if coupon_result
        metadata["user_coupon_id"] = coupon_result.user_coupon.id.to_s
        metadata["coupon_code"] = coupon_result.coupon.code
      end
      metadata
    end

    def expire_previous_checkout_session!(session_id, user_coupon:, previous_token:)
      expired_session = Stripe::Checkout::Session.expire(session_id)
      if expired_session.respond_to?(:status) && expired_session.status == "complete"
        abort_completed_previous_session!(user_coupon: user_coupon, previous_token: previous_token, session_id: session_id)
      end
    rescue Stripe::InvalidRequestError => e
      handle_expire_invalid_request!(e, session_id: session_id, user_coupon: user_coupon, previous_token: previous_token)
    end

    def handle_expire_invalid_request!(error, session_id:, user_coupon:, previous_token:)
      message = error.message.to_s
      if error.code == "resource_missing" || error.http_status == 404 || message.match?(/expired/i)
        Rails.logger.info("Previous checkout session #{session_id} already expired or missing")
        return
      end

      if message.match?(/complete/i)
        abort_completed_previous_session!(user_coupon: user_coupon, previous_token: previous_token, session_id: session_id)
      end

      existing = Stripe::Checkout::Session.retrieve(session_id)
      status = existing.respond_to?(:status) ? existing.status : nil
      return if status == "expired"

      abort_completed_previous_session!(user_coupon: user_coupon, previous_token: previous_token, session_id: session_id)
    end

    def abort_completed_previous_session!(user_coupon:, previous_token:, session_id:)
      CouponRedemptionService.mark_payment_pending!(
        user_coupon_id: user_coupon.id,
        token: previous_token,
        session_id: session_id
      )
      raise InvalidCoupon, "Este cupón ya tiene un pago en curso"
    end

    def validate_redirect_url!(url)
      unless FrontendUrl.same_origin_url?(url, app_url)
        raise InvalidRedirectUrl, "URL de redirección inválida"
      end

      url
    end
  end
end
