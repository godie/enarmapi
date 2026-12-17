require "test_helper"

# db/seeds.rb (el padre) NO debe cargar datos de demo en produccion, y el seed
# de especialidades no debe introducir duplicados sobre categorias existentes.
# Ver enarmapi#191.
class ParentSeedTest < ActiveSupport::TestCase
  # Declara las fixtures que usa (no depender de que otra clase las cargue: el
  # orden de los tests es aleatorio). Ver enarmapi#191/#203.
  fixtures :categories, :users

  PARENT_SEED = Rails.root.join("db/seeds.rb")

  test "parent seed does not run demo data in production" do
    # Se simula produccion con un stub de Rails.env.
    Rails.env.stub(:production?, true) do
      assert_no_difference([ "ClinicalCase.count" ]) do
        load PARENT_SEED
      end
    end
  end

  test "parent seed does not create an admin with development defaults in production" do
    Rails.env.stub(:production?, true) do
      before = User.where(email: "admin@example.com").count
      load PARENT_SEED
      assert_equal before, User.where(email: "admin@example.com").count,
                   "no debe crearse el admin de ejemplo en produccion"
    end
  end

  test "parent seed preserves existing category ids and does not touch legacy categories" do
    legacy = Category.create!(name: "General")
    ClinicalCase.create!(name: "Caso heredado", category: legacy, status: :published)
    legacy_id = legacy.id

    # El seed padre (en test) crea la categoria demo de urgencias; no renombra
    # ni duplica "General": eso lo hace db:seed:specialties.
    load PARENT_SEED

    assert_equal legacy_id, legacy.reload.id
    assert_equal "General", legacy.name, "el seed padre no debe tocar las categorias legadas"
    assert_equal legacy_id, ClinicalCase.find_by(name: "Caso heredado").category_id
  end

  test "parent seed uses the canonical urgencias name and does not create another legacy row" do
    # El fixture trae una categoria 'Urgencias' (como el prod viejo). El seed
    # padre crea el nombre canonico 'Medicina De Urgencias' pero NO debe crear
    # otra fila 'Urgencias'.
    legacy = Category.find_by!(name: "Urgencias")

    load PARENT_SEED

    assert_equal 1, Category.where(name: "Urgencias").count, "no debe duplicarse 'Urgencias'"
    assert_equal legacy.id, Category.find_by(name: "Urgencias").id, "la fila legada no se toca"
    assert Category.exists?(name: "Medicina De Urgencias"), "debe existir el nombre canonico"
  end

  test "parent seed loads the achievements (product data) in every environment" do
    achievement = Achievement.find_by(name: "Pionero del Saber")
    achievement&.user_achievements&.delete_all
    achievement&.destroy

    load PARENT_SEED

    assert Achievement.exists?(name: "Pionero del Saber")
  end
end
