require "test_helper"

class V2PaymentsWebhookTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @user = users(:player_one)
  end

  def signed_header(payload)
    secret = "whsec_synthetic_test_secret"
    timestamp = Time.current.to_i
    signature = OpenSSL::HMAC.hexdigest("SHA256", secret, "#{timestamp}.#{payload}")
    { "Stripe-Signature" => "t=#{timestamp},v1=#{signature}" }
  end

  test "webhook does not require JWT auth (Stripe does not send one)" do
    # Stripe manda Stripe-Signature, no Authorization. Si el endpoint exigiera
    # JWT responderia 401 en vez de procesar el evento.
    Stripe::Webhook.stubs(:construct_event).raises(Stripe::SignatureVerificationError.new("bad signature", "hdr"))

    post "/v2/payments/webhook",
      params: { type: "checkout.session.completed" }.to_json,
      headers: { "Content-Type" => "application/json" }

    assert_response :bad_request
  end

  test "webhook activates the subscription on checkout.session.completed" do
    checkout_session = stub(
      subscription: "sub_123",
      customer: "cus_123",
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" }
    )
    event = mock(type: "checkout.session.completed", data: mock(object: checkout_session))
    Stripe::Webhook.stubs(:construct_event).returns(event)

    assert_difference("Subscription.count", 1) do
      post "/v2/payments/webhook",
        params: {}.to_json,
        headers: { "Content-Type" => "application/json" }
    end

    assert_response :success
    subscription = Subscription.order(:id).last
    assert_equal @user.id, subscription.user_id
    assert_equal "premium_monthly", subscription.plan
    assert_equal "active", subscription.status
    assert_equal "sub_123", subscription.stripe_subscription_id
  end

  test "modern signed webhook reads current_period_end from the subscription item" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_123", stripe_customer_id: "cus_123"
    )
    period_end = Time.utc(2027, 3, 1).to_i
    # Formato Basil: el periodo esta en items.data, no en la suscripcion.
    payload = {
      id: "evt_synthetic_1", type: "customer.subscription.updated",
      data: { object: {
        id: "sub_123", status: "past_due",
        items: { data: [ { id: "si_1", current_period_end: period_end } ] }
      } }
    }.to_json
    post "/v2/payments/webhook", params: payload,
         headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))

    assert_response :success
    subscription.reload
    assert_equal "past_due", subscription.status
    assert_equal Time.at(period_end), subscription.current_period_end
  end

  test "legacy webhook with top-level current_period_end still works" do
    StripeService.stubs(:webhook_secret).returns("whsec_synthetic_test_secret")
    subscription = Subscription.create!(
      user: @user, plan: "premium_monthly", status: "active",
      stripe_subscription_id: "sub_123", stripe_customer_id: "cus_123"
    )
    period_end = Time.utc(2027, 4, 1).to_i
    payload = {
      id: "evt_synthetic_2", type: "customer.subscription.updated",
      data: { object: { id: "sub_123", status: "active", current_period_end: period_end } }
    }.to_json
    post "/v2/payments/webhook", params: payload,
         headers: { "Content-Type" => "application/json" }.merge(signed_header(payload))

    assert_response :success
    assert_equal Time.at(period_end), subscription.reload.current_period_end
  end
end
