require "test_helper"

class SpecialistApplicationTest < ActiveSupport::TestCase
  fixtures :users

  setup do
    @user = users(:player_one)
    @admin = users(:admin)
  end

  test "cedula is stored encrypted and decrypts back" do
    application = SpecialistApplication.create!(user: @user, cedula: " 12345678 ")

    assert_not_includes application.ciphertext_cedula, "12345678"
    assert_includes application.ciphertext_cedula, "--"
    assert_equal "12345678", application.reload.cedula
  end

  test "decrypts pre-refactor ciphertext produced directly by MessageEncryptor" do
    legacy_key = Rails.application.key_generator.generate_key(SpecialistApplication::ENCRYPTION_SALT, 32)
    legacy_ciphertext = ActiveSupport::MessageEncryptor.new(legacy_key).encrypt_and_sign("99887766")

    application = SpecialistApplication.create!(user: @user, ciphertext_cedula: legacy_ciphertext)

    assert_equal "99887766", application.reload.cedula
  end

  test "blank cedula assignment stores nil and fails presence validation" do
    [ nil, "", "   " ].each do |blank_value|
      application = SpecialistApplication.new(user: @user, cedula: blank_value)

      assert_nil application.ciphertext_cedula
      assert_nil application.cedula
      assert_not application.valid?
      assert application.errors[:ciphertext_cedula].present?
    end
  end

  test "invalid or wrong-key ciphertext_cedula rescues InvalidMessage and returns nil" do
    application = SpecialistApplication.create!(user: @user, cedula: "12345678")
    application.update_column(:ciphertext_cedula, "corrupted-ciphertext")

    assert_nil application.reload.cedula

    wrong_key = Rails.application.key_generator.generate_key("different-salt", 32)
    wrong_ciphertext = ActiveSupport::MessageEncryptor.new(wrong_key).encrypt_and_sign("12345678")
    application.update_column(:ciphertext_cedula, wrong_ciphertext)

    assert_nil application.reload.cedula
  end

  test "invalid signature on ciphertext_cedula rescues InvalidSignature and returns nil" do
    application = SpecialistApplication.create!(user: @user, cedula: "12345678")

    failing_encryptor = Object.new
    failing_encryptor.define_singleton_method(:decrypt_and_verify) do |_ciphertext|
      raise ActiveSupport::MessageVerifier::InvalidSignature
    end

    EncryptableAttribute.stub(:encryptor_for, failing_encryptor) do
      assert_nil application.cedula
    end
  end

  test "requires cedula and rejection reason when rejected" do
    assert_not SpecialistApplication.new(user: @user).valid?

    rejected = SpecialistApplication.new(user: @user, cedula: "12345678", status: :rejected)
    assert_not rejected.valid?

    rejected.rejection_reason = "Documento incompleto"
    assert rejected.valid?
  end

  test "allows only one pending application per user" do
    SpecialistApplication.create!(user: @user, cedula: "12345678")

    duplicate = SpecialistApplication.new(user: @user, cedula: "87654321")
    assert_not duplicate.valid?
    assert_includes duplicate.errors[:user_id], "ya tiene una solicitud pendiente"

    duplicate.status = :rejected
    duplicate.rejection_reason = "Duplicada"
    assert duplicate.valid?
  end

  test "database enforces a single pending application per user even without validations" do
    SpecialistApplication.create!(user: @user, cedula: "12345678")

    assert_raises(ActiveRecord::RecordNotUnique) do
      SpecialistApplication.insert_all!([
        { user_id: @user.id, status: 0, ciphertext_cedula: "otro",
          created_at: Time.current, updated_at: Time.current }
      ])
    end

    SpecialistApplication.insert_all!([
      { user_id: @user.id, status: 2, rejection_reason: "Duplicada", ciphertext_cedula: "otro",
        created_at: Time.current, updated_at: Time.current }
    ])
  end

  test "records reviewer and reviewed_at" do
    application = SpecialistApplication.create!(user: @user, cedula: "12345678")
    application.update!(status: :approved, reviewer: @admin, reviewed_at: Time.current)

    assert_equal @admin, application.reload.reviewer
    assert_not_nil application.reviewed_at
  end
end
