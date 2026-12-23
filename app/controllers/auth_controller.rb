class AuthController < ApplicationController
  # Clave compuesta (IP + SHA256(email)): un atacante no puede bloquear a una
  # victima desde otra IP, y un campus/NAT no bloquea a usuarios distintos.
  # Tope generoso por IP para contener abuso masivo.
  rate_limit to: 10, within: 1.minute, only: :auth_user, name: "login_composite",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> { "#{request.remote_ip}:#{ApplicationController.digest_identifier(params[:email].to_s.strip.downcase)}" },
    with: RATE_LIMIT_RESPONSE
  rate_limit to: 60, within: 1.minute, only: :auth_user, name: "login_ip",
    store: RATE_LIMIT_STORE_PROXY, by: -> { request.remote_ip }, with: RATE_LIMIT_RESPONSE

  def auth_user
    login_value = params[:email].to_s.strip.downcase
    # busca por email o por username (case-insensitive)
    user = User.where("lower(email) = :v OR lower(username) = :v", v: login_value).first

    if user&.authenticate(params[:password])
      token = JsonWebToken.encode(user_id: user.id, ver: user.token_version)
      render json: { token: token }, status: :ok
    else
      render json: { error: "Credenciales inválidas", error_code: "invalid_credentials" }, status: :unauthorized
    end
  end
end
