require "test_helper"

class FlashcardTest < ActiveSupport::TestCase
  test "requires a non-empty text rejection_reason when creating as not_approved" do
    card = Flashcard.new(front: "Q", back: "A", status: "not_approved")
    assert_not card.valid?
    assert_includes card.errors[:rejection_reason], "es obligatorio"

    card.rejection_reason = "   "
    assert_not card.valid?
    assert_includes card.errors[:rejection_reason], "es obligatorio"

    card.rejection_reason = 123
    assert_not card.valid?
    assert_includes card.errors[:rejection_reason], "debe ser texto"

    card.rejection_reason = "  Contenido inexacto  "
    assert card.valid?
    assert_equal "Contenido inexacto", card.rejection_reason
  end

  test "requires a non-empty text rejection_reason when transitioning to not_approved" do
    card = Flashcard.create!(front: "Q", back: "A", status: "published")

    assert_not card.update(status: "not_approved")
    assert_includes card.errors[:rejection_reason], "es obligatorio"
    assert_equal "published", card.reload.status

    assert_not card.update(status: "not_approved", rejection_reason: "   ")
    assert_equal "published", card.reload.status

    assert_not card.update(status: "not_approved", rejection_reason: true)
    assert_includes card.errors[:rejection_reason], "debe ser texto"
    assert_equal "published", card.reload.status

    assert card.update(status: "not_approved", rejection_reason: "  Falta referencia  ")
    assert_equal "not_approved", card.reload.status
    assert_equal "Falta referencia", card.rejection_reason
  end

  test "allows editing legacy not_approved flashcards with nil rejection_reason" do
    card = Flashcard.create!(front: "Legacy Q", back: "Legacy A", status: "waiting_approval")
    card.update_columns(status: "not_approved", rejection_reason: nil)

    assert card.reload.update(front: "Edited Q")
    assert_equal "Edited Q", card.reload.front
    assert_equal "not_approved", card.status
    assert_nil card.rejection_reason

    assert card.update(back: "Edited A", status: "not_approved")
    assert_equal "Edited A", card.reload.back
    assert_nil card.rejection_reason
  end
end
