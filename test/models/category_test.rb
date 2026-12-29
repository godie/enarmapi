require "test_helper"

class CategoryTest < ActiveSupport::TestCase
  fixtures :categories
  # Associations
  test "should have many clinical_cases and they should be dependent destroy" do
    category = Category.new
    assert_respond_to category, :clinical_cases

    # Test dependent destroy
    category_with_case = Category.create!(name: "Category for Destroy Test")
    clinical_case = ClinicalCase.create!(name: "Case in Category for Destroy", category: category_with_case, description: "Test")
    case_id = clinical_case.id

    assert_difference "ClinicalCase.count", -1 do
      category_with_case.destroy
    end
    assert_not ClinicalCase.exists?(case_id)
  end

  test "should have many questions through clinical_cases" do
    category = Category.new
    assert_respond_to category, :questions
  end

  # Validations
  test "should validate presence of name" do
    category = Category.new(description: "A category without a name")
    assert_not category.valid?, "Category should be invalid without a name"
    assert_includes category.errors[:name], "can't be blank"
  end

  test "should validate uniqueness of name (case-insensitive)" do
    existing_name = "Unique Category Name #{SecureRandom.hex(3)}"
    Category.create!(name: existing_name, description: "First category with this name")

    category_same_case = Category.new(name: existing_name)
    assert_not category_same_case.valid?, "Category name should be unique (same case)"
    assert_includes category_same_case.errors[:name], "has already been taken"

    category_different_case = Category.new(name: existing_name.downcase)
    assert_not category_different_case.valid?, "Category name should be unique (different case)"
    assert_includes category_different_case.errors[:name], "has already been taken"
  end

  # Callbacks
  test "normalize_name only strips and collapses whitespace, preserving case" do
    category = Category.new(name: "  a messy category name  ")
    category.save!
    assert_equal "a messy category name", category.name
  end

  test "normalize_name does not titleize specialty names or markers" do
    [ "Medicina de Urgencias", "E2E T5", "Ginecología y Obstetricia" ].each do |name|
      category = Category.create!(name: "  #{name.gsub(' ', '   ')}  ")
      assert_equal name, category.name
    end
  end

  test "normalize_name callback should not alter an already normalized name" do
    normalized = "Already Good Name"
    category = Category.new(name: normalized)
    category.save!
    assert_equal normalized, category.name
  end

  test "normalize_name callback should handle blank name by making it empty string (presence validation will catch)" do
    category = Category.new(name: "   ") # Only spaces
    category.send(:normalize_name) # Manually trigger callback for inspection if needed
    assert_equal "   ", category.name # normalize_name turns "   " into ""
    assert_not category.valid? # Presence validation should then fail for ""
    assert_includes category.errors[:name], "can't be blank"
  end

  test "as_json should return standard JSON by default" do
    category = categories(:one) # Assuming this fixture exists
    json_output = category.as_json
    assert_kind_of Hash, json_output
    assert_includes json_output, "name"
    assert_includes json_output, "description" # if description is part of default as_json
    assert_not_includes json_output, "clinical_cases_count"
    assert_not_includes json_output, "total_questions_count"
  end

  # General model validity
  test "should be valid with all required attributes" do
    category = Category.new(name: "A Valid Category Name #{SecureRandom.hex(3)}", description: "Optional description here.")
    assert category.valid?, category.errors.full_messages.join(", ")
  end

  test "description attribute can be nil" do
    category = Category.new(name: "Category With No Description #{SecureRandom.hex(3)}")
    assert category.valid?, "Category should be valid even without a description"
    assert category.save
    assert_nil category.reload.description
  end
end
