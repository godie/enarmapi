require "test_helper"

class UserFlashcardTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(username: "ufuser", email: "uf@example.com", password: "password123")
    @flashcard = Flashcard.create!(front: "Q", back: "A", status: "published")
  end

  test "due includes cards never reviewed (next_review nil)" do
    card = UserFlashcard.create!(user: @user, flashcard: @flashcard)

    assert_includes UserFlashcard.due, card
  end

  test "due includes cards whose next_review is in the past" do
    card = UserFlashcard.create!(user: @user, flashcard: @flashcard, next_review: 1.day.ago)

    assert_includes UserFlashcard.due, card
  end

  test "due excludes cards scheduled in the future" do
    card = UserFlashcard.create!(user: @user, flashcard: @flashcard, next_review: 2.days.from_now)

    assert_not_includes UserFlashcard.due, card
  end
end
