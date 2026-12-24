require "test_helper"

class SpecialistInvitationTest < ActiveSupport::TestCase
  fixtures :users

  test "requires unique digest and expiration" do
    admin = users(:admin)
    SpecialistInvitation.create!(token_digest: "digest-1", expires_at: 1.day.from_now, created_by: admin)

    duplicate = SpecialistInvitation.new(token_digest: "digest-1", expires_at: 1.day.from_now, created_by: admin)
    assert_not duplicate.valid?

    missing_expiration = SpecialistInvitation.new(token_digest: "digest-2", created_by: admin)
    assert_not missing_expiration.valid?
  end

  test "active scope excludes used and expired invitations" do
    admin = users(:admin)
    active = SpecialistInvitation.create!(token_digest: "active", expires_at: 1.day.from_now, created_by: admin)
    SpecialistInvitation.create!(token_digest: "used", expires_at: 1.day.from_now, created_by: admin, used_at: Time.current)
    SpecialistInvitation.create!(token_digest: "expired", expires_at: 1.day.ago, created_by: admin)

    assert_equal [ active ], SpecialistInvitation.active.to_a
  end
end
