class AuthController < ApplicationController
  # Identificador primero + tope por IP: evita que un NAT compartido bloquee a
  # usuarios distintos y a la vez limita el abuso por IP.
  rate_limit to: 10, within: 1.minute, only: :auth_user, name: "login_identifier",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> { params[:email].to_s.strip.downcase.presence || request.remote_ip },
    with: RATE_LIMIT_RESPONSE
  rate_limit to: 60, within: 1.minute, only: :auth_user, name: "login_ip",
    store: RATE_LIMIT_STORE_PROXY, by: -> { request.remote_ip }, with: RATE_LIMIT_RESPONSE

  def auth_user
    login_value = params[:email].to_s.strip.downcase
    # busca por email o por username (case-insensitive)
    user = User.where("lower(email) = :v OR lower(username) = :v", v: login_value).first

    if user&.authenticate(params[:password])
      token = JsonWebToken.encode(user_id: user.id)
      render json: { token: token }, status: :ok
    else
      render json: { error: "Credenciales inválidas" }, status: :unauthorized
    end
  end
end
