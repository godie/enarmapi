# frozen_string_literal: true

require "securerandom"
require "digest"

# Tokens de invitacion de un solo uso: solo se persiste SHA256 del token,
# nunca el valor en claro. La consumicion es condicional y atomica.
class SpecialistInvitationToken
  DEFAULT_TTL = 7.days
  DIGEST_SALT = "specialist-invitation-token".freeze

  def self.digest(raw)
    Digest::SHA256.hexdigest("#{DIGEST_SALT}:#{raw}")
  end

  def self.issue(created_by:, expires_in: DEFAULT_TTL)
    raw = SecureRandom.urlsafe_base64(32)
    invitation = SpecialistInvitation.create!(
      created_by: created_by,
      token_digest: digest(raw),
      expires_at: Time.current + expires_in
    )
    [ raw, invitation ]
  end

  def self.consume(raw)
    return nil if raw.blank?

    invitation = SpecialistInvitation.active.find_by(token_digest: digest(raw))
    return nil unless invitation

    now = Time.current
    consumed = SpecialistInvitation.where(id: invitation.id, used_at: nil)
                                   .where("expires_at > ?", now)
                                   .update_all(used_at: now) == 1
    return nil unless consumed

    invitation.used_at = now
    invitation
  end
end
