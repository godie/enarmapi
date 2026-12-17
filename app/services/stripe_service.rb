require "stripe"

# Integracion con Stripe. La cuenta es de Mexico: las tarjetas mexicanas
# (Visa/Mastercard/Amex) se cobran en MXN, ver https://stripe.com/mx/pricing
class StripeService
  class NotConfigured < StandardError; end
  class UnknownPlan < StandardError; end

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

    def app_url
      ENV["APP_URL"].presence
    end

    def configured?
      secret_key.present?
    end

    def create_checkout_session(user:, plan_id:, success_url:, cancel_url:)
      plan = PLANS.fetch(plan_id) { raise UnknownPlan, "Plan desconocido: #{plan_id}" }
      raise NotConfigured, "STRIPE_SECRET_KEY no configurada" unless configured?

      Stripe.api_key = secret_key
      params = {
        mode: "subscription",
        line_items: [ line_item_for(plan) ],
        success_url: success_url,
        cancel_url: cancel_url,
        client_reference_id: user.id.to_s,
        metadata: metadata_for(user, plan_id),
        subscription_data: { metadata: metadata_for(user, plan_id) }
      }
      params[:customer_email] = user.email if user.email.present?

      Stripe::Checkout::Session.create(params)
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

    def metadata_for(user, plan_id)
      { "user_id" => user.id.to_s, "plan" => plan_id }
    end
  end
end
