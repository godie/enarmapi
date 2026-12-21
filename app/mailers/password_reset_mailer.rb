class PasswordResetMailer < ApplicationMailer
  # Envia el link para restablecer la contraseña.
  def reset_password(user, token)
    @user = user
    @token = token
    @reset_url = FrontendUrl.reset_password_url(token)

    mail to: user.email, subject: "Restablece tu contraseña de ENARM"
  end
end
