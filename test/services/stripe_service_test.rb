require "test_helper"

class StripeServiceTest < ActiveSupport::TestCase
  fixtures :users

  setup do
    @user = users(:player_one)
  end

  test "raises NotConfigured without a secret key" do
    StripeService.stubs(:secret_key).returns(nil)

    error = assert_raises(StripeService::NotConfigured) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "premium_monthly", success_url: "https://a.test/ok", cancel_url: "https://a.test/ko"
      )
    end
    assert_match(/STRIPE_SECRET_KEY/, error.message)
  end

  test "raises UnknownPlan for an unknown plan" do
    assert_raises(StripeService::UnknownPlan) do
      StripeService.create_checkout_session(
        user: @user, plan_id: "nope", success_url: "https://a.test/ok", cancel_url: "https://a.test/ko"
      )
    end
  end

  test "creates a subscription checkout session in MXN" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")

    expected = {
      mode: "subscription",
      line_items: [ {
        price_data: {
          currency: "mxn",
          unit_amount: 9900,
          recurring: { interval: "month" },
          product_data: { name: "ENARM Premium Mensual" }
        },
        quantity: 1
      } ],
      success_url: "https://enarm.test/ok",
      cancel_url: "https://enarm.test/ko",
      client_reference_id: @user.id.to_s,
      metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" },
      subscription_data: { metadata: { "user_id" => @user.id.to_s, "plan" => "premium_monthly" } },
      customer_email: @user.email
    }

    Stripe::Checkout::Session.expects(:create).with(expected).returns(stub(url: "https://checkout.stripe.com/x", id: "cs_1"))

    session = StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly", success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko"
    )

    assert_equal "https://checkout.stripe.com/x", session.url
  end

  test "uses the configured price id when present" do
    StripeService.stubs(:secret_key).returns("sk_test_123")
    StripeService.stubs(:app_url).returns("https://enarm.test")
    ENV["STRIPE_PRICE_PREMIUM_MONTHLY"] = "price_abc"

    Stripe::Checkout::Session.expects(:create).with { |params|
      params[:line_items].first == { price: "price_abc", quantity: 1 }
    }.returns(stub(url: "https://checkout.stripe.com/x", id: "cs_1"))

    StripeService.create_checkout_session(
      user: @user, plan_id: "premium_monthly", success_url: "https://enarm.test/ok", cancel_url: "https://enarm.test/ko"
    )
  ensure
    ENV.delete("STRIPE_PRICE_PREMIUM_MONTHLY")
  end
end
