class PasswordResetsController < ApplicationController
  # El flujo de reset es el unico endpoint sin auth: el usuario todavia no
  # puede iniciar sesion.

  # POST /users/password/forgot
  # Body: { email }
  # Siempre responde 200, exista o no el email: no se filtra que correos estan
  # registrados.
  def create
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
  def update
    user = nil
    saved = false

    PasswordResetToken.transaction do
      record = PasswordResetToken.find_usable_for_current_email(params[:token])
      break if record.nil?

      user = record.user
      new_password = params[:password]
      confirmation = params[:password_confirmation]
      # NUL bytes/tipos no string hacen que bcrypt lanze ArgumentError (500):
      # rechazarlos antes de asignar, sin consumir el token.
      unless new_password.is_a?(String) && !new_password.include?("\0") &&
             (confirmation.nil? || confirmation.is_a?(String))
        user.errors.add(:password, "es invalida")
        raise ActiveRecord::Rollback
      end
      user.password = new_password
      user.password_confirmation = confirmation
      user.email_verified_at ||= Time.current if record.matches_user_email?(user)

      # Validar ANTES de consumir: una contrasena invalida no debe quemar el
      # token de un solo uso. Ver enarmapi#204 (fix forward).
      unless user.valid?
        raise ActiveRecord::Rollback
      end

      PasswordResetToken.consume(params[:token])
      saved = user.save
    end

    if user.nil?
      render json: { error: "El enlace es inválido o ya expiró" }, status: :bad_request
    elsif saved
      render json: { message: "Tu contraseña fue actualizada. Ya puedes iniciar sesión." }
    else
      render json: { errors: user.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # POST /users/password/reset/validate
  # Body: { token }
  # Permite al frontend saber si el link sigue siendo valido.
  # Solo acepta el token en el cuerpo del POST (nunca en la query string).
  def validate
    raw_token = request.request_parameters["token"]
    if raw_token.is_a?(String) && raw_token.present?
      token = PasswordResetToken.find_usable_for_current_email(raw_token)
    end

    render json: { valid: token.present? }
  end

  private

  # Sin SMTP configurado el envio falla. No se rompe el endpoint (el usuario
  # ya recibio un 200 generico), pero queda registrado en el log.
  def deliver_reset_email(user, token)
    PasswordResetMailer.reset_password(user, token).deliver_now
  rescue StandardError => e
    Rails.logger.error("Password reset email failed for user #{user.id}: #{e.class} - #{e.message}")
  end
end
