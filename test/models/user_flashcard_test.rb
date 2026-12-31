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

  test "first-time review differentiates intervals by quality and matches preview_intervals" do
    frozen_time = Time.current.change(usec: 0)

    {
      1 => { interval: 0, status: "learning", repetitions: 0, label: "En esta sesión" },
      3 => { interval: 1, status: "reviewing", repetitions: 1, label: "1 día" },
      4 => { interval: 3, status: "reviewing", repetitions: 1, label: "3 días" },
      5 => { interval: 6, status: "reviewing", repetitions: 1, label: "6 días" }
    }.each do |quality, expected|
      fc = Flashcard.create!(front: "Q#{quality}", back: "A#{quality}", status: "published")
      card = UserFlashcard.create!(user: @user, flashcard: fc)
      previews = card.preview_intervals(now: frozen_time)

      assert_equal expected[:interval], previews[quality][:days]
      assert_equal expected[:label], previews[quality][:label]

      card.review(quality, now: frozen_time)

      assert_equal expected[:interval], card.interval
      assert_equal expected[:status], card.status
      assert_equal expected[:repetitions], card.repetitions
      assert_equal frozen_time + expected[:interval].days, card.next_review
    end
  end

  test "rating below 3 resets to learning and remains due immediately" do
    frozen_time = Time.current.change(usec: 0)
    card = UserFlashcard.create!(
      user: @user,
      flashcard: @flashcard,
      repetitions: 2,
      interval: 10,
      status: "reviewing",
      next_review: 1.hour.ago
    )

    card.review(1, now: frozen_time)

    assert_equal "learning", card.status
    assert_equal 0, card.repetitions
    assert_equal 0, card.interval
    assert_equal frozen_time, card.next_review
    assert_includes UserFlashcard.due, card
  end

  test "subsequent repetitions produce distinct monotonic preview_intervals that match review" do
    frozen_time = Time.current.change(usec: 0)
    card = UserFlashcard.create!(
      user: @user,
      flashcard: @flashcard,
      repetitions: 1,
      interval: 3,
      ease_factor: 2.5,
      status: "reviewing"
    )

    previews = card.preview_intervals(now: frozen_time)
    assert_equal 0, previews[1][:days]
    assert_operator previews[3][:days], :<, previews[4][:days]
    assert_operator previews[4][:days], :<, previews[5][:days]

    card.review(4, now: frozen_time)
    assert_equal previews[4][:days], card.interval
    assert_equal frozen_time + previews[4][:days].days, card.next_review
  end
end
