require "test_helper"

# La lista fija de especialidades vive en db/seeds/specialties.rb y se carga con
# los seeds. Ver enarmapi#191.
class SpecialtiesSeedTest < ActiveSupport::TestCase
  setup do
    load Rails.root.join("db/seeds/specialties.rb")
  end

  test "seeds create the fixed specialty list" do
    assert Category.exists?(name: "Cardiología")
    assert Category.exists?(name: "Medicina De Urgencias")
    assert Category.exists?(name: "Pediatría")
  end

  test "seeds are idempotent: running them twice does not duplicate" do
    count = Category.count
    load Rails.root.join("db/seeds/specialties.rb")

    assert_equal count, Category.count
  end

  test "seeded specialties have a description" do
    # Una especialidad que solo existe por el seed (no viene en fixtures).
    category = Category.find_by(name: "Genética Médica")
    assert_not_nil category
    assert category.description.present?
  end

  test "seed does not overwrite the description of an existing specialty" do
    category = Category.find_by(name: "Cardiología")
    category.update!(description: "Editada a mano")
    load Rails.root.join("db/seeds/specialties.rb")

    assert_equal "Editada a mano", category.reload.description
  end
end
