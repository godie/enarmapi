class V2PaymentsController < ApplicationController
  before_action :authenticate_user!

  # POST /v2/payments/create-checkout-session
  # TODO: implementar la sesion de checkout con el proveedor de pagos.
  # Ver godie/enarmapi#126: falta decidir proveedor (Stripe no opera en Mexico).
  def create_checkout_session
    render json: { error: "Pagos no configurados" }, status: :not_implemented
  end
end
