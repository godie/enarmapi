require "test_helper"

# Invitaciones de un solo uso: solo digest en BD, caducidad y consumo atomico.
class SpecialistInvitationTokenTest < ActiveSupport::TestCase
  fixtures :users

  setup do
    @admin = users(:admin)
  end

  test "issue stores only a digest and returns the raw token once" do
    raw, invitation = SpecialistInvitationToken.issue(created_by: @admin)

    assert_not_equal raw, invitation.token_digest
    assert_equal SpecialistInvitationToken.digest(raw), invitation.token_digest
    assert_not_includes invitation.attributes.values.compact.map(&:to_s).join(" "), raw
    assert_equal @admin, invitation.created_by
    assert_not invitation.used?
    assert_not invitation.expired?
  end

  test "consume marks the invitation used and rejects a second use" do
    raw, invitation = SpecialistInvitationToken.issue(created_by: @admin)

    consumed = SpecialistInvitationToken.consume(raw)
    assert_equal invitation, consumed
    assert consumed.used?
    assert invitation.reload.used?
    assert_nil SpecialistInvitationToken.consume(raw)
  end

  test "consume rejects expired, unknown and blank tokens" do
    raw, invitation = SpecialistInvitationToken.issue(created_by: @admin, expires_in: -1.minute)
    assert invitation.expired?
    assert_nil SpecialistInvitationToken.consume(raw)
    assert_nil SpecialistInvitationToken.consume("token-inexistente")
    assert_nil SpecialistInvitationToken.consume(nil)
  end
end
