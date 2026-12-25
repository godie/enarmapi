# frozen_string_literal: true

# Solicitud de especialista. La cedula se guarda cifrada (nunca en claro en BD)
# mediante EncryptableAttribute con clave derivada de secret_key_base.
class SpecialistApplication < ApplicationRecord
  include EncryptableAttribute

  ENCRYPTION_SALT = "specialist-application-cedula".freeze

  encryptable_attribute :cedula, column: :ciphertext_cedula, salt: ENCRYPTION_SALT

  belongs_to :user
  belongs_to :invitation, class_name: "SpecialistInvitation", optional: true
  belongs_to :reviewer, class_name: "User", foreign_key: :reviewed_by_id, optional: true

  enum :status, { pending: 0, approved: 1, rejected: 2, revoked: 3 }, default: :pending

  validates :ciphertext_cedula, presence: true
  validates :cedula, format: { with: /\A\d{5,32}\z/, message: "no tiene un formato válido" }
  validates :rejection_reason, presence: true, if: :rejected?
  validates :user_id, uniqueness: { conditions: -> { where(status: :pending) }, if: :pending?,
                                    message: "ya tiene una solicitud pendiente" }
  validates :user_id, uniqueness: { conditions: -> { where(status: :approved) }, if: :approved?,
                                    message: "ya tiene una aprobación vigente" }
end
