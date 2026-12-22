require "test_helper"

class ClinicalCaseTest < ActiveSupport::TestCase
  fixtures :users, :categories
  # Associations
  test "should belong to category" do
    clinical_case = ClinicalCase.new
    assert_respond_to clinical_case, :category
    assert_respond_to clinical_case, :category_id
  end

  test "should have many questions and they should be dependent destroy" do
    clinical_case = ClinicalCase.new
    assert_respond_to clinical_case, :questions

    # Test dependent destroy
    cc_with_questions = ClinicalCase.create!(name: "CC for Q Destroy Test", category: categories(:one), description: "Test")
    question = Question.create!(text: "Q in CC for Destroy", clinical_case: cc_with_questions)
    question_id = question.id

    assert_difference "Question.count", -1 do
      cc_with_questions.destroy
    end
    assert_not Question.exists?(question_id)
  end

  test "should accept nested attributes for questions and allow destroy" do
    # Test accepts_nested_attributes_for by creating/updating with nested params
    # Test allow_destroy by using _destroy flag
    clinical_case = ClinicalCase.new
    assert_respond_to clinical_case, :questions_attributes=

    # Further tests for nested attributes functionality are below (e.g., test "can accept nested attributes for creating questions")
  end

  # Validations
  test "should validate presence of name" do
    clinical_case = ClinicalCase.new(category: categories(:one), description: "A case without a name")
    assert_not clinical_case.valid?, "Clinical case should be invalid without a name"
    assert_includes clinical_case.errors[:name], "can't be blank"
  end

  test "should be invalid without a category" do
    clinical_case = ClinicalCase.new(name: "Case without category association")
    assert_not clinical_case.valid?, "Clinical case should be invalid without a category"
    assert_includes clinical_case.errors[:category], "must exist" # `belongs_to` adds this
  end

  # Setup for general tests
  setup do
    @category = categories(:one) # From fixtures
  end

  test "should be valid with a name and category" do
    clinical_case = ClinicalCase.new(
      name: "Valid Clinical Case Name",
      description: "This is an optional description.",
      category: @category
    )
    assert clinical_case.valid?, clinical_case.errors.full_messages.join(", ")
  end

  test "description attribute can be nil" do
    clinical_case = ClinicalCase.new(name: "Case With No Description", category: @category)
    assert clinical_case.valid?
    assert clinical_case.save
    assert_nil clinical_case.reload.description
  end

  test "can accept nested attributes for creating questions" do
    attributes = {
      name: "Case Created with Nested Questions",
      category_id: @category.id,
      description: "Test case description",
      questions_attributes: [
        { text: "First nested question text" },
        { text: "Second nested question text" }
      ]
    }
    assert Category.find_by(id: @category.id), "Prerequisite: Category with ID #{@category.id} must exist"

    clinical_case = ClinicalCase.new(attributes)

    assert clinical_case.valid?, "ClinicalCase with nested Qs should be valid. Errors: #{clinical_case.errors.full_messages.join(", ")}"
    assert clinical_case.save, "Failed to save ClinicalCase with nested Qs. Errors: #{clinical_case.errors.full_messages.join(", ")}"
    clinical_case.reload # Reload to get questions from DB
    assert_equal 2, clinical_case.questions.count, "Should have created 2 questions via nesting"
    assert_equal "First nested question text", clinical_case.questions.first.text
  end

  test "can update nested questions' attributes" do
    clinical_case_to_update = ClinicalCase.create!(name: "Case for Updating Nested Qs", category: @category, description: "Test")
    question = Question.create!(text: "Initial Q text", clinical_case: clinical_case_to_update)

    clinical_case_to_update.update!(questions_attributes: [
      { id: question.id, text: "Updated Q text" }
    ])
    assert_equal "Updated Q text", question.reload.text
  end

  test "can destroy nested questions using _destroy attribute flag" do
    cc_for_destroy_nested_q = ClinicalCase.create!(name: "Case for Destroying Nested Q", category: @category, description: "Test")
    q_to_keep = Question.create!(text: "Question to be kept", clinical_case: cc_for_destroy_nested_q)
    q_to_destroy = Question.create!(text: "Question to be destroyed", clinical_case: cc_for_destroy_nested_q)

    assert_equal 2, cc_for_destroy_nested_q.questions.count

    cc_for_destroy_nested_q.update!(questions_attributes: [
      { id: q_to_destroy.id, _destroy: "1" } # Mark for destruction
    ])
    cc_for_destroy_nested_q.reload # Reload from DB

    assert_equal 1, cc_for_destroy_nested_q.questions.count, "Should have one question remaining"
    assert_equal q_to_keep, cc_for_destroy_nested_q.questions.first
    assert_raises(ActiveRecord::RecordNotFound) { Question.find(q_to_destroy.id) }
  end

  test "per_page class attribute should be 10 (will_paginate convention)" do
    # This tests the class attribute `self.per_page` often used by will_paginate.
    # If Kaminari is used (`paginates_per`), this test would need adjustment.
    assert_equal 10, ClinicalCase.per_page
  end

  test "image should be invalid when content type is not png or jpg" do
    clinical_case = ClinicalCase.new(name: "Case with invalid image type", category: @category)
    clinical_case.image.attach(
      io: StringIO.new("fake-image-content"),
      filename: "case.gif",
      content_type: "image/gif"
    )

    assert_not clinical_case.valid?
    assert_includes clinical_case.errors[:image], "debe ser PNG o JPG"
  end

  test "image should be invalid when larger than 5 MB" do
    clinical_case = ClinicalCase.new(name: "Case with large image", category: @category)
    clinical_case.image.attach(
      io: StringIO.new("a" * (5.megabytes + 1)),
      filename: "large.jpg",
      content_type: "image/jpeg"
    )

    assert_not clinical_case.valid?
    assert_includes clinical_case.errors[:image], "no debe superar 5 MB"
  end

  test "image should be valid when jpg and up to 5 MB" do
    clinical_case = ClinicalCase.new(name: "Case with valid image", category: @category)
    clinical_case.image.attach(
      io: StringIO.new("a" * 1024),
      filename: "valid.jpg",
      content_type: "image/jpeg"
    )

    assert clinical_case.valid?, clinical_case.errors.full_messages.join(", ")
  end

  test "pending_cap_exceeded? counts only pending cases for the user" do
    user = users(:user_one)
    ClinicalCase::MAX_PENDING_PER_USER.times do |i|
      ClinicalCase.create!(name: "Published #{i}", category: @category, status: :published, user: user)
    end

    assert_not ClinicalCase.pending_cap_exceeded?(user)

    ClinicalCase::MAX_PENDING_PER_USER.times do |i|
      ClinicalCase.create!(name: "Pending #{i}", category: @category, status: :pending, user: user)
    end

    assert ClinicalCase.pending_cap_exceeded?(user)
  end

  test "create_for_user! raises PendingCapExceeded when enforce_pending_cap is true and cap reached" do
    user = users(:user_one)
    ClinicalCase::MAX_PENDING_PER_USER.times do |i|
      ClinicalCase.create!(name: "Capped #{i}", category: @category, status: :pending, user: user)
    end

    error = assert_raises(ClinicalCase::PendingCapExceeded) do
      ClinicalCase.create_for_user!(
        user: user,
        attributes: { name: "Over Cap", category_id: @category.id },
        enforce_pending_cap: true
      )
    end

    assert_equal ClinicalCase.pending_cap_error_message, error.message
  end

  test "create_for_user! bypasses pending cap when enforce_pending_cap is false" do
    admin = users(:admin)
    ClinicalCase::MAX_PENDING_PER_USER.times do |i|
      ClinicalCase.create!(name: "Admin Capped #{i}", category: @category, status: :pending, user: admin)
    end

    created = ClinicalCase.create_for_user!(
      user: admin,
      attributes: { name: "Admin Allowed", category_id: @category.id, status: :published },
      enforce_pending_cap: false
    )

    assert created.persisted?
    assert created.published?
    assert_equal admin.id, created.user_id
  end
end
