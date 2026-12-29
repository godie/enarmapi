require "stripe"

# Integracion con Stripe. La cuenta es de Mexico: las tarjetas mexicanas
# (Visa/Mastercard/Amex) se cobran en MXN, ver https://stripe.com/mx/pricing
class StripeService
  class NotConfigured < StandardError; end
  class UnknownPlan < StandardError; end
  class InvalidRedirectUrl < StandardError; end
  class InvalidCoupon < StandardError; end

  DEFAULT_APP_URL = FrontendUrl::DEFAULT_ORIGIN
  DEFAULT_INVOICE_LIMIT = 12
  MAX_INVOICE_LIMIT = 12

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
      if coupon_result
        user_coupon = coupon_result.user_coupon
        now = Time.current
        # Si existe una reserva viva (p. ej. resultado indeterminado del
        # proveedor), se reutilizan sus parametros exactos y su token para
        # conservar la misma clave de idempotencia en el reintento.
        active_token = user_coupon.reservation_token if user_coupon.reserved_at && user_coupon.reserved_at > now - CouponRedemptionService::RESERVATION_TTL
        if active_token.present?
          stored_params = user_coupon.checkout_params
          retry_params = stored_params.present? ? JSON.parse(stored_params) : nil
          remaining = retry_params && retry_params["expires_at"].to_i - now.to_i
          if remaining.nil? || remaining < CouponRedemptionService::MIN_RETRY_EXPIRY_WINDOW.to_i ||
             retry_params.dig("metadata", "plan") != plan_id
            raise InvalidCoupon, "Este cupón ya tiene un pago en curso"
          end
          reservation_token = active_token
          params = retry_params
        else
          reservation_token = SecureRandom.hex(16)
          metadata["reservation_token"] = reservation_token
          params[:subscription_data][:metadata] = metadata
          params[:discounts] = [ coupon_result.stripe_discount ]
          params[:expires_at] = (now + CouponRedemptionService::CHECKOUT_EXPIRES_IN).to_i
          unless CouponRedemptionService.reserve!(
            user_coupon: user_coupon, token: reservation_token, now: now,
            checkout_params: JSON.generate(params)
          )
            raise InvalidCoupon, "Este cupón ya tiene un pago en curso"
          end
        end
      end

      # Ante un error o timeout del proveedor NO se libera la reserva: el
      # resultado puede ser indeterminado y el reintento debe usar la misma
      # clave de idempotencia. Solo se vincula la sesion tras exito confirmado.
      session = if reservation_token
        idempotency_key = "coupon-#{coupon_result.user_coupon.id}-#{reservation_token}"
        Stripe::Checkout::Session.create(params, { idempotency_key: idempotency_key })
      else
        Stripe::Checkout::Session.create(params)
      end

      if coupon_result
        linked = CouponRedemptionService.record_checkout_session!(
          user_coupon: coupon_result.user_coupon, token: reservation_token, session_id: session.id
        )
        raise InvalidCoupon, "Este cupón ya tiene un pago en curso" unless linked
      end

      session
    end

    def cancel_subscription_at_period_end(stripe_subscription_id)
      raise NotConfigured, "STRIPE_SECRET_KEY no configurada" unless configured?

      Stripe.api_key = secret_key
      Stripe::Subscription.update(stripe_subscription_id, { cancel_at_period_end: true })
    end

    def create_billing_portal_session(customer_id:, return_url:)
      raise NotConfigured, "STRIPE_SECRET_KEY no configurada" unless configured?

      validated_return_url = validate_redirect_url!(return_url)
      Stripe.api_key = secret_key
      Stripe::BillingPortal::Session.create(
        customer: customer_id,
        return_url: validated_return_url
      )
    end

    def list_invoices(customer_id:, limit: DEFAULT_INVOICE_LIMIT)
      raise NotConfigured, "STRIPE_SECRET_KEY no configurada" unless configured?

      capped_limit = [ [ limit.to_i, 1 ].max, MAX_INVOICE_LIMIT ].min
      Stripe.api_key = secret_key
      Stripe::Invoice.list(customer: customer_id, limit: capped_limit)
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

    def validate_redirect_url!(url)
      unless FrontendUrl.same_origin_url?(url, app_url)
        raise InvalidRedirectUrl, "URL de redirección inválida"
      end

      url
    end
  end
end
