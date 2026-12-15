require "test_helper"

class V2PaymentsWebhookTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @user = users(:player_one)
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
end
