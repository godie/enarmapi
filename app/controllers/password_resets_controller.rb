class PasswordResetsController < ApplicationController
  # forgot: 5/15min por SHA256(email). Trade-off aceptado: un atacante que
  # conozca el email puede demorar el reset de esa cuenta 15 min; se mitigaba
  # antes con tokens de un solo uso y se prefiere no abrir flood de correos.
  rate_limit to: 5, within: 15.minutes, only: :create, name: "forgot_identifier",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> { ApplicationController.digest_identifier(params[:email].to_s.strip.downcase) },
    with: RATE_LIMIT_RESPONSE
  rate_limit to: 40, within: 15.minutes, only: :create, name: "forgot_ip",
    store: RATE_LIMIT_STORE_PROXY, by: -> { request.remote_ip }, with: RATE_LIMIT_RESPONSE
  # reset/validate leen SOLO el cuerpo (request.request_parameters), igual que
  # las acciones: ?token= basura no debe rotar el bucket. El digest del token
  # reutiliza PasswordResetToken.digest (SHA256), nunca texto plano.
  rate_limit to: 10, within: 15.minutes, only: :update, name: "reset_token",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> { reset_token_rate_limit_key },
    with: RATE_LIMIT_RESPONSE
  rate_limit to: 60, within: 15.minutes, only: :update, name: "reset_ip",
    store: RATE_LIMIT_STORE_PROXY, by: -> { request.remote_ip }, with: RATE_LIMIT_RESPONSE
  rate_limit to: 20, within: 15.minutes, only: :validate, name: "validate_token",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> { reset_token_rate_limit_key },
    with: RATE_LIMIT_RESPONSE
  rate_limit to: 60, within: 15.minutes, only: :validate, name: "validate_ip",
    store: RATE_LIMIT_STORE_PROXY, by: -> { request.remote_ip }, with: RATE_LIMIT_RESPONSE

  # El flujo de reset es el unico endpoint sin auth: el usuario todavia no
  # puede iniciar sesion.
  # POST /users/password/forgot
  # Body: { email }
  # Siempre responde 200, exista o no el email: no se filtra que correos estan
  # registrados.
  def create
    FrontendUrl.origin!

    email = params[:email].to_s.strip.downcase
    user = User.find_by("lower(email) = ?", email)

    if user && user.password_digest.present?
      token = PasswordResetToken.issue_for(user)
      deliver_reset_email(user, token)
    end

    render json: {
      message: "Si el correo está registrado, recibirás las instrucciones para restablecer tu contraseña."
    }
  end

  # POST /users/password/reset
  # Body: { token, password, password_confirmation }
  # Solo acepta el token en el cuerpo del POST (nunca en la query string).
  def update
    raw_token = body_reset_token
    unless raw_token
      render json: { error: "El enlace es inválido o ya expiró" }, status: :bad_request
      return
    end

    user = nil
    saved = false

    PasswordResetToken.transaction do
      # Un solo bloqueo cubre lectura del token, validacion del usuario,
      # guardado de la clave y marcado del token como usado. Cualquier fallo
      # revierte TODO (incluido el consumo). Ver enarmapi#204 / #215.
      record = PasswordResetToken.usable.lock.find_by(
        token_digest: PasswordResetToken.digest(raw_token)
      )
      break if record.nil?

      user = record.user.lock!
      unless record.matches_user_email?(user)
        user = nil
        break
      end

      new_password = params[:password]
      confirmation = params[:password_confirmation]
      # Rechazar antes de asignar: bcrypt lanza ArgumentError con NUL bytes, y
      # un password blank o una confirmacion ausente dejarian el digest intacto
      # pero consumirian el token. Los espacios validos se conservan.
      valid_input = new_password.is_a?(String) && new_password.present? &&
                    !new_password.include?("\0") && new_password.bytesize <= 72 &&
                    confirmation.is_a?(String) && confirmation == new_password
      unless valid_input
        user.errors.add(:password, "es invalida")
        raise ActiveRecord::Rollback
      end
      user.password = new_password
      user.password_confirmation = confirmation
      user.email_verified_at ||= Time.current

      raise ActiveRecord::Rollback unless user.save

      # Solo tras guardar con exito se consume el token, bajo el mismo lock.
      record.update!(used_at: Time.current)
      saved = true
    end

    if user.nil?
      render json: { error: "El enlace es inválido o ya expiró" }, status: :bad_request
    elsif saved
      render json: { message: "Tu contraseña fue actualizada. Ya puedes iniciar sesión." }
    else
      render json: { errors: user.errors.full_messages }, status: :unprocessable_content
    end
  end

  # POST /users/password/reset/validate
  # Body: { token }
  # Permite al frontend saber si el link sigue siendo valido.
  # Solo acepta el token en el cuerpo del POST (nunca en la query string).
  def validate
    raw_token = body_reset_token
    token = PasswordResetToken.find_usable_for_current_email(raw_token) if raw_token

    render json: { valid: token.present? }
  end

  private

  def body_reset_token
    raw_token = request.request_parameters["token"]
    raw_token if raw_token.is_a?(String) && raw_token.present?
  end

  def reset_token_rate_limit_key
    token = body_reset_token
    token ? "tok:#{PasswordResetToken.digest(token)}" : "ip:#{request.remote_ip}"
  end

  # Sin SMTP configurado el envio falla. No se rompe el endpoint (el usuario
  # ya recibio un 200 generico), pero queda registrado en el log.
  def deliver_reset_email(user, token)
    PasswordResetMailer.reset_password(user, token).deliver_now
  rescue StandardError => e
    Rails.logger.error("Password reset email failed for user #{user.id}: #{e.class} - #{e.message}")
  end
end
