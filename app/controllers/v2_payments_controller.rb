class V2PaymentsController < ApplicationController
  SETTLED_PAYMENT_STATUSES = %w[paid no_payment_required].freeze
  # Un evento de pago fallido rezagado o repetido solo expira suscripciones
  # que sigan pendientes; nunca degrada una activa/prueba/mora. Ver #256.
  PENDING_SUBSCRIPTION_STATUSES = %w[pending incomplete].freeze
  CANCELLABLE_STATUSES = %w[active trialing].freeze
  ATTENTION_SUBSCRIPTION_STATUSES = %w[past_due unpaid paused].freeze

  before_action :authenticate_user!
  # El webhook lo llama Stripe, que no manda JWT: se autentica por firma.
  skip_before_action :authenticate_user!, only: [ :webhook ]
  before_action :require_stripe_enabled!, only: [ :create_checkout_session, :create_billing_portal_session, :invoices ]
  before_action :reject_coupons_when_disabled!, only: [ :create_checkout_session ]

  # GET /v2/payments/subscription
  # Suscripcion priorizada del usuario (active/trialing primero, luego mora/pausa,
  # y por ultimo el registro mas reciente finalizado o incompleto).
  def subscription
    subscription = prioritized_subscription_for(Current.user)

    if subscription.nil?
      return render json: { subscription: nil, has_subscription: false }
    end

    render json: {
      has_subscription: CANCELLABLE_STATUSES.include?(subscription.status),
      subscription: serialize_subscription(subscription)
    }
  end

  # POST /v2/payments/subscription/cancel
  # Programa la cancelacion al final del periodo actual en Stripe (idempotente).
  def cancel_subscription
    # Un historial mas reciente (incomplete/canceled) no debe tapar una
    # suscripcion activa que todavia se puede cancelar.
    subscription = manageable_subscription_for(Current.user)

    if subscription.nil?
      return render json: { error: "No tienes una suscripción activa para cancelar" }, status: :not_found
    end

    if subscription.cancel_at_period_end?
      return render json: {
        has_subscription: true,
        subscription: serialize_subscription(subscription)
      }, status: :ok
    end

    stripe_subscription = StripeService.cancel_subscription_at_period_end(subscription.stripe_subscription_id)

    cancel_flag = field(stripe_subscription, :cancel_at_period_end)
    subscription.cancel_at_period_end = cancel_flag.nil? ? true : ActiveModel::Type::Boolean.new.cast(cancel_flag)
    updated_status = field(stripe_subscription, :status)
    subscription.status = updated_status if updated_status.present? && Subscription::STATUSES.include?(updated_status)
    period_end = period_end_from(stripe_subscription)
    subscription.current_period_end = Time.at(period_end) if period_end
    subscription.save!

    render json: {
      has_subscription: true,
      subscription: serialize_subscription(subscription)
    }, status: :ok
  rescue StripeService::NotConfigured
    render json: { error: "Los pagos todavía no están disponibles", available: false }, status: :service_unavailable
  rescue Stripe::StripeError => e
    Rails.logger.error("Stripe cancel error: #{e.message}")
    render json: { error: "No se pudo cancelar la suscripción" }, status: :bad_gateway
  end

  # GET /v2/payments/plans
  # Precios reales desde StripeService::PLANS. No llama a Stripe.
  def plans
    render json: {
      plans: StripeService::PLANS.map { |id, plan|
        {
          id: id,
          name: plan[:name],
          amount_cents: plan[:amount_cents],
          currency: plan[:currency],
          interval: plan[:interval],
          tax_included: plan.fetch(:tax_included, false)
        }
      }
    }
  end

  # POST /v2/payments/create-checkout-session
  # Crea la sesion de checkout en Stripe. El frontend recibe { url } y redirige.
  def create_checkout_session
    coupon_code = params[:couponCode].presence || params[:coupon_code].presence
    session_args = {
      user: Current.user,
      plan_id: params[:planId] || params[:plan_id],
      success_url: success_url,
      cancel_url: cancel_url
    }
    session_args[:coupon_code] = coupon_code if coupon_code.present?

    session = StripeService.create_checkout_session(**session_args)

    render json: { url: session.url, session_id: session.id }
  rescue StripeService::UnknownPlan
    render json: { error: "Plan desconocido" }, status: :bad_request
  rescue StripeService::InvalidRedirectUrl
    render json: { error: "URL de redirección inválida" }, status: :bad_request
  rescue StripeService::InvalidCoupon => e
    render json: { error: e.message }, status: :unprocessable_content
  rescue StripeService::NotConfigured
    render json: { error: "Los pagos todavía no están disponibles", available: false }, status: :service_unavailable
  rescue Stripe::StripeError => e
    Rails.logger.error("Stripe checkout error: #{e.message}")
    render json: { error: "No se pudo iniciar el pago" }, status: :bad_gateway
  end

  # POST /v2/payments/billing-portal-session
  # Crea una sesion del portal de facturacion de Stripe para actualizar metodo de pago.
  def create_billing_portal_session
    customer_id = stripe_customer_id_for(Current.user)
    if customer_id.blank?
      return render json: { error: "No encontramos una cuenta de facturación asociada a tu suscripción." }, status: :not_found
    end

    session = StripeService.create_billing_portal_session(
      customer_id: customer_id,
      return_url: billing_portal_return_url
    )

    render json: { url: session.url }
  rescue StripeService::InvalidRedirectUrl
    render json: { error: "URL de redirección inválida" }, status: :bad_request
  rescue StripeService::NotConfigured
    render json: { error: "Los pagos todavía no están disponibles", available: false }, status: :service_unavailable
  rescue Stripe::StripeError => e
    Rails.logger.error("Stripe billing portal error: #{e.message}")
    render json: { error: "No se pudo abrir el portal de facturación" }, status: :bad_gateway
  end

  # GET /v2/payments/invoices
  # Devuelve las facturas mas recientes de todos los clientes de Stripe
  # vinculados a las suscripciones del usuario (maximo 12).
  def invoices
    customer_ids = stripe_customer_ids_for(Current.user)
    if customer_ids.empty?
      return render json: { invoices: [] }, status: :ok
    end

    raw_invoices = customer_ids.flat_map do |customer_id|
      invoice_list = StripeService.list_invoices(
        customer_id: customer_id,
        limit: StripeService::DEFAULT_INVOICE_LIMIT
      )
      field(invoice_list, :data) || Array(invoice_list)
    end
    raw_invoices = raw_invoices.each_with_index
                              .sort_by { |invoice, index| [ -field(invoice, :created).to_i, index ] }
                              .first(StripeService::MAX_INVOICE_LIMIT)
                              .map(&:first)

    render json: {
      invoices: raw_invoices.map { |invoice| serialize_invoice(invoice) }
    }, status: :ok
  rescue StripeService::NotConfigured
    render json: { error: "Los pagos todavía no están disponibles", available: false }, status: :service_unavailable
  rescue Stripe::StripeError => e
    Rails.logger.error("Stripe invoices error: #{e.message}")
    render json: { error: "No se pudo cargar el historial de facturas" }, status: :bad_gateway
  end

  # POST /v2/payments/webhook
  # Stripe notifica el estado de la suscripcion. Requiere la firma verificada.
  def webhook
    payload = request.body.read
    signature = request.headers["Stripe-Signature"]
    event = Stripe::Webhook.construct_event(payload, signature, StripeService.webhook_secret)

    case event.type
    when "checkout.session.completed"
      handle_completed(event.data.object)
    when "checkout.session.async_payment_succeeded"
      handle_async_payment_succeeded(event.data.object)
    when "checkout.session.async_payment_failed"
      handle_async_payment_failed(event.data.object)
    when "checkout.session.expired"
      handle_checkout_expired(event.data.object)
    when "customer.subscription.updated", "customer.subscription.deleted"
      handle_subscription_update(event.data.object)
    end

    render json: { received: true }, status: :ok
  rescue JSON::ParserError, Stripe::SignatureVerificationError => e
    Rails.logger.warn("Webhook invalido: #{e.message}")
    render json: { error: "Payload invalido" }, status: :bad_request
  rescue Stripe::StripeError => e
    Rails.logger.error("Webhook error: #{e.message}")
    render json: { error: "Error del proveedor" }, status: :bad_gateway
  end

  private

  def require_stripe_enabled!
    return if FeatureFlags.enabled?(FeatureFlags::STRIPE, user: Current.user)

    render json: { error: "Los pagos todavía no están disponibles", available: false }, status: :service_unavailable
  end

  # Con la bandera 'coupons' OFF no se crea descuento ni reserva: se rechaza
  # cualquier couponCode antes de llamar a Stripe.
  def reject_coupons_when_disabled!
    return if params[:couponCode].blank? && params[:coupon_code].blank?
    return if FeatureFlags.enabled?(FeatureFlags::COUPONS, user: Current.user)

    render json: { error: "Los cupones todavía no están disponibles", available: false }, status: :service_unavailable
  end

  def handle_completed(checkout_session)
    stripe_subscription_id = field(checkout_session, :subscription)
    return if stripe_subscription_id.blank?

    metadata = field(checkout_session, :metadata)
    user = User.find_by(id: metadata&.[]("user_id"))
    return unless user

    subscription = Subscription.find_or_initialize_by(stripe_subscription_id: stripe_subscription_id).tap do |sub|
      sub.user = user
      sub.plan = metadata["plan"]
      sub.stripe_customer_id = field(checkout_session, :customer)
      sub.status = if settled_payment?(checkout_session)
        "active"
      elsif sub.persisted? && sub.status == "active"
        sub.status
      else
        "incomplete"
      end
      sub.save!
    end

    if settled_payment?(checkout_session)
      mark_user_coupon_used(metadata, field(checkout_session, :id))
    elsif subscription.status != "active"
      mark_user_coupon_payment_pending(checkout_session, metadata)
    end
  end

  def handle_async_payment_succeeded(checkout_session)
    stripe_subscription_id = field(checkout_session, :subscription)
    return if stripe_subscription_id.blank?

    metadata = field(checkout_session, :metadata)
    user = User.find_by(id: metadata&.[]("user_id"))
    subscription = Subscription.find_or_initialize_by(stripe_subscription_id: stripe_subscription_id)
    return if subscription.new_record? && user.nil?

    subscription.user = user if user
    plan = metadata&.[]("plan")
    subscription.plan = plan if plan.present?
    customer = field(checkout_session, :customer)
    subscription.stripe_customer_id = customer if customer.present?
    subscription.status = "active"
    subscription.save!

    mark_user_coupon_used(metadata, field(checkout_session, :id))
  end

  def handle_async_payment_failed(checkout_session)
    release_coupon_reservation(field(checkout_session, :metadata), session_id: field(checkout_session, :id))
    stripe_subscription_id = field(checkout_session, :subscription)
    return if stripe_subscription_id.blank?

    Subscription.transaction do
      subscription = Subscription.lock.find_by(stripe_subscription_id: stripe_subscription_id)
      return unless subscription && PENDING_SUBSCRIPTION_STATUSES.include?(subscription.status)

      subscription.status = "incomplete_expired"
      subscription.save!
    end
  end

  def handle_checkout_expired(checkout_session)
    release_coupon_reservation(field(checkout_session, :metadata), session_id: field(checkout_session, :id))
  end

  def settled_payment?(checkout_session)
    SETTLED_PAYMENT_STATUSES.include?(field(checkout_session, :payment_status))
  end

  # Unica fuente de la suscripcion gestionable: GET y POST eligen la misma fila
  # (active/trialing con vinculo de Stripe), incluso si hay filas sin ID o
  # historial mas reciente.
  def manageable_subscription_for(user)
    user.subscriptions.where(status: CANCELLABLE_STATUSES)
        .where.not(stripe_subscription_id: [ nil, "" ])
        .order(created_at: :desc, id: :desc).first
  end

  def prioritized_subscription_for(user)
    manageable_subscription_for(user) ||
      user.subscriptions.where(status: ATTENTION_SUBSCRIPTION_STATUSES)
          .order(created_at: :desc, id: :desc).first ||
      user.subscriptions.order(created_at: :desc, id: :desc).first
  end

  def stripe_customer_id_for(user)
    prioritized_subscription_for(user)&.stripe_customer_id.presence ||
      user.subscriptions.where.not(stripe_customer_id: [ nil, "" ])
          .order(created_at: :desc, id: :desc)
          .pick(:stripe_customer_id)
  end

  # Todos los clientes de Stripe asociados a las suscripciones del usuario,
  # mas recientes primero y sin repetidos.
  def stripe_customer_ids_for(user)
    user.subscriptions.where.not(stripe_customer_id: [ nil, "" ])
        .order(created_at: :desc, id: :desc)
        .pluck(:stripe_customer_id).uniq
  end

  def mark_user_coupon_used(metadata, session_id)
    user_coupon_id = metadata&.[]("user_coupon_id")
    return if user_coupon_id.blank?

    consumed = CouponRedemptionService.consume!(user_coupon_id: user_coupon_id,
                                               token: metadata&.[]("reservation_token"), session_id: session_id)
    CouponRedemptionService.flag_reconciliation_needed!(user_coupon_id: user_coupon_id) unless consumed
  end

  def mark_user_coupon_payment_pending(checkout_session, metadata)
    user_coupon_id = metadata&.[]("user_coupon_id")
    return if user_coupon_id.blank?

    CouponRedemptionService.mark_payment_pending!(
      user_coupon_id: user_coupon_id,
      token: metadata&.[]("reservation_token"),
      session_id: field(checkout_session, :id)
    )
  end

  def release_coupon_reservation(metadata, session_id: nil)
    user_coupon_id = metadata&.[]("user_coupon_id")
    token = metadata&.[]("reservation_token")
    return if user_coupon_id.blank? || token.blank?

    user_coupon = UserCoupon.find_by(id: user_coupon_id)
    return unless user_coupon

    CouponRedemptionService.release!(user_coupon: user_coupon, token: token, session_id: session_id)
  end

  def serialize_subscription(subscription)
    {
      id: subscription.id,
      plan: subscription.plan,
      plan_name: StripeService::PLANS.dig(subscription.plan, :name) || subscription.plan,
      status: subscription.status,
      cancel_at_period_end: subscription.cancel_at_period_end,
      current_period_end: subscription.current_period_end,
      created_at: subscription.created_at
    }
  end

  def serialize_invoice(invoice)
    created = field(invoice, :created)
    created_at = created ? Time.at(created).utc.iso8601 : nil
    amount_paid = field(invoice, :amount_paid)
    amount_due = field(invoice, :amount_due)

    {
      id: field(invoice, :id),
      number: field(invoice, :number),
      status: field(invoice, :status),
      amount_paid_cents: amount_paid.nil? ? nil : amount_paid.to_i,
      amount_due_cents: amount_due.nil? ? nil : amount_due.to_i,
      currency: field(invoice, :currency),
      created_at: created_at,
      hosted_invoice_url: field(invoice, :hosted_invoice_url),
      invoice_pdf: field(invoice, :invoice_pdf)
    }
  end

  def handle_subscription_update(stripe_subscription)
    subscription = Subscription.find_by(stripe_subscription_id: field(stripe_subscription, :id))
    return unless subscription

    subscription.status = field(stripe_subscription, :status)
    cancel_flag = field(stripe_subscription, :cancel_at_period_end)
    subscription.cancel_at_period_end = ActiveModel::Type::Boolean.new.cast(cancel_flag) unless cancel_flag.nil?
    period_end = period_end_from(stripe_subscription)
    subscription.current_period_end = Time.at(period_end) if period_end
    subscription.save!
  end

  # Desde la API Basil (2025-03-31) el periodo vive en items.data, no en la
  # suscripcion. Se conserva el respaldo para eventos antiguos. Ver #227.
  # Con varios items se toma el fin de periodo mas tardio, sin depender del
  # orden en que Stripe devuelva los items.
  def period_end_from(stripe_subscription)
    items = field(stripe_subscription, :items)
    data = field(items, :data)
    from_items = Array(data).filter_map { |item| field(item, :current_period_end) }.max
    from_items || field(stripe_subscription, :current_period_end)
  rescue NoMethodError, TypeError
    nil
  end

  def field(object, key)
    return nil unless object
    object.respond_to?(key) ? object.public_send(key) : (object[key] if object.respond_to?(:[]))
  end

  # Las URLs de retorno se construyen siempre desde APP_URL para evitar open redirects.
  def success_url
    "#{StripeService.app_url}/dashboard?payment=success"
  end

  def cancel_url
    "#{StripeService.app_url}/checkout?payment=cancelled"
  end

  def billing_portal_return_url
    "#{StripeService.app_url}/suscripcion"
  end
end
