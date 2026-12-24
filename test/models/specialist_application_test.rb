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
    assert_equal "12345678", application.reload.cedula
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
