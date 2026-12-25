# frozen_string_literal: true

# Solicitud de especialista. La cedula se guarda cifrada (nunca en claro en BD)
# con el mismo patron que AiSettings: clave derivada de secret_key_base.
class SpecialistApplication < ApplicationRecord
  ENCRYPTION_SALT = "specialist-application-cedula".freeze

  belongs_to :user
  belongs_to :invitation, optional: true
  belongs_to :reviewer, class_name: "User", foreign_key: :reviewed_by_id, optional: true

  enum :status, { pending: 0, approved: 1, rejected: 2, revoked: 3 }, default: :pending

  validates :ciphertext_cedula, presence: true
  validates :rejection_reason, presence: true, if: :rejected?
  validates :user_id, uniqueness: { conditions: -> { where(status: :pending) }, if: :pending?,
                                    message: "ya tiene una solicitud pendiente" }
  validates :user_id, uniqueness: { conditions: -> { where(status: :approved) }, if: :approved?,
                                    message: "ya tiene una aprobación vigente" }

  def self.encryptor
    ActiveSupport::MessageEncryptor.new(Rails.application.key_generator.generate_key(ENCRYPTION_SALT, 32))
  end

  def cedula
    ciphertext = self[:ciphertext_cedula]
    return nil if ciphertext.blank?

    self.class.encryptor.decrypt_and_verify(ciphertext)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveSupport::MessageVerifier::InvalidSignature
    nil
  end

  def cedula=(value)
    plain = value.to_s.strip
    self[:ciphertext_cedula] = plain.present? ? self.class.encryptor.encrypt_and_sign(plain) : nil
  end
end
