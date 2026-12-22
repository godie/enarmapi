require "securerandom"
require "digest"

# Token de un solo uso para restablecer la contraseña.
# Se guarda el digest (SHA-256), nunca el token en claro: si alguien lee la
# tabla no puede usarlos para resettingear una contraseña.
class PasswordResetToken < ApplicationRecord
  belongs_to :user

  VALIDITY = 30.minutes

  validates :token_digest, presence: true, uniqueness: true
  validates :expires_at, presence: true

  scope :usable, -> { where(used_at: nil).where("expires_at > ?", Time.current) }

  # Genera y guarda un token. Devuelve el token en claro (solo se envia por
  # email, nunca se persiste).
  def self.issue_for(user)
    token = SecureRandom.urlsafe_base64(32)
    transaction do
      user.password_reset_tokens.usable.update_all(used_at: Time.current)
      create!(
        user: user,
        email: user.email.to_s.strip.downcase.presence,
        token_digest: digest(token),
        expires_at: VALIDITY.from_now
      )
    end
    token
  end

  # Busca un token en claro, valida que el correo del usuario coincida con el
  # correo al momento de emisión y lo marca como usado de forma atómica.
  # Los tokens previos a la migración sin `email` registrado fallan cerrado
  # (devuelven `nil` sin modificar al usuario; al expirar en 30 min, el usuario
  # simplemente solicita un enlace nuevo).
  def self.consume(token)
    transaction do
      record = usable.lock.find_by(token_digest: digest(token.to_s))
      next nil if record.nil?

      user = record.user.lock!
      next nil unless record.matches_user_email?(user)

      record.update!(used_at: Time.current)
      record
    end
  end

  def self.find_usable_for_current_email(token)
    record = usable.includes(:user).find_by(token_digest: digest(token.to_s))
    return nil unless record&.matches_user_email?

    record
  end

  def self.digest(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  def matches_user_email?(target_user = user)
    return false if email.blank? || target_user&.email.blank?

    email.strip.downcase == target_user.email.to_s.strip.downcase
  end
end
