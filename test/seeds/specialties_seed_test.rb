require "test_helper"

# La lista fija de especialidades vive en db/seeds/specialties.rb y se carga con
# la tarea `db:seed:specialties`. Ver enarmapi#191.
class SpecialtiesSeedTest < ActiveSupport::TestCase
  SPECIALTIES_FILE = Rails.root.join("db/seeds/specialties.rb")

  def run_seed!
    load SPECIALTIES_FILE
  end

  # Arranca de una base con las categorias de fixtures ya renombradas (se corre
  # el seed una vez); cada test trabaja sobre ese estado.
  setup do
    run_seed!
  end

  test "seeds create the fixed specialty list" do
    assert Category.exists?(name: "Cardiología")
    assert Category.exists?(name: "Medicina De Urgencias")
    assert Category.exists?(name: "Pediatría")
  end

  test "seeds are idempotent: running them twice does not duplicate" do
    count = Category.count
    run_seed!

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
    run_seed!

    assert_equal "Editada a mano", category.reload.description
  end

  # --- Renombrado de categorias legadas ---
  test "renames a legacy category keeping the id and its clinical cases" do
    # Estado real de prod: solo existe la fila legada (sin el nombre canonico).
    Category.where(name: [ "General", "Medicina General" ]).delete_all
    legacy = Category.create!(name: "General")
    clinical_case = ClinicalCase.create!(name: "Caso legacy", category: legacy, status: :published)
    legacy_id = legacy.id

    run_seed!

    legacy.reload
    assert_equal legacy_id, legacy.id, "el id debe conservarse"
    assert_equal "Medicina General", legacy.name, "el nombre debe actualizarse"
    assert_equal legacy_id, clinical_case.reload.category_id, "el caso no debe reasignarse"
    assert_equal 1, Category.where(name: [ "General", "Medicina General" ]).count,
                 "no debe quedar una categoria duplicada"
  end

  test "renames a legacy category whose spelling only differs by accents" do
    # utf8mb4_unicode_ci hace que 'Pediatria' == 'Pediatría': el mapeo explicito
    # debe corregir la grafia sobre la MISMA fila, no crear otra.
    categ = Category.find_by(name: "Pediatría")
    # update_column no valida: simula la fila legada guardada con la grafia vieja.
    categ.update_column(:name, "Pediatria")

    run_seed!

    categ.reload
    assert_equal "Pediatría", categ.name
    assert_equal 1, Category.where(name: [ "Pediatria", "Pediatría" ]).count,
                 "no debe duplicarse por la diferencia de acentos"
  end

  test "aborts with a diagnostic when the legacy and the canonical category are different rows" do
    # Con el estado del setup ya existe "Medicina De Urgencias"; se agrega el
    # legado "Urgencias" como OTRA fila.
    canonical = Category.find_by!(name: "Medicina De Urgencias")
    legacy = Category.create!(name: "Urgencias")
    refute_equal legacy.id, canonical.id

    error = assert_raises(MedicalSpecialties::LegacyCollisionError) { run_seed! }
    assert_includes error.message, "Colision"
    assert_includes error.message, legacy.id.to_s
    assert_includes error.message, canonical.id.to_s
  end

  test "a collision does not apply any change (transaction rollback)" do
    Category.create!(name: "Urgencias") # colision con "Medicina De Urgencias" del setup
    before = Category.order(:id).pluck(:id, :name)

    assert_raises(MedicalSpecialties::LegacyCollisionError) { run_seed! }

    assert_equal before, Category.order(:id).pluck(:id, :name), "nada debe cambiar"
  end

  test "running the seed twice after a legacy rename is stable" do
    Category.where(name: [ "General", "Medicina General" ]).delete_all
    legacy = Category.create!(name: "General")
    ClinicalCase.create!(name: "Caso", category: legacy, status: :published)

    run_seed!
    count = Category.count
    name = legacy.reload.name

    run_seed!

    assert_equal count, Category.count
    assert_equal "Medicina General", name
    assert_equal "Medicina General", legacy.reload.name
  end
end
