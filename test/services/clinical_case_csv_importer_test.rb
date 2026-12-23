require "test_helper"
require "csv"
require "tmpdir"
require Rails.root.join("app/services/clinical_case_csv_importer")

# CSV sintetico, sin contenido real de exámenes. Ver enarmapi#218.
class ClinicalCaseCsvImporterTest < ActiveSupport::TestCase
  HEADERS = %w[
    case_number proposed_title case_text proposed_specialty question_number
    question_text option_A option_B option_C option_D correct_letter reviewer_notes
  ].freeze

  def csv_file(rows, headers: HEADERS, bom: true)
    file = Tempfile.new([ "synthetic", ".csv" ])
    # Mantener la referencia hasta teardown: si el objeto se recoge antes de
    # que el importador lea el archivo, Tempfile ya lo elimino del disco.
    (@csv_files ||= []) << file
    csv = CSV.generate do |out|
      out << headers
      rows.each { |row| out << headers.map { |h| row[h] } }
    end
    file.write(bom ? "\uFEFF#{csv}" : csv)
    file.close
    file
  end

  def synthetic_rows
    [
      { "case_number" => "1", "proposed_title" => "Titulo sintetico", "case_text" => "Caso sintetico de prueba",
        "proposed_specialty" => "Cardiología", "question_number" => "1", "question_text" => "Pregunta sintetica",
        "option_A" => "A", "option_B" => "B", "option_C" => "C", "option_D" => "D",
        "correct_letter" => "B", "reviewer_notes" => "" },
      { "case_number" => "1", "proposed_title" => "", "case_text" => "",
        "proposed_specialty" => "", "question_number" => "2", "question_text" => "Segunda pregunta",
        "option_A" => "A", "option_B" => "B", "option_C" => "C", "option_D" => "D",
        "correct_letter" => "D", "reviewer_notes" => "" }
    ]
  end

  setup do
    @csv_files = []
    Category.find_or_create_by!(name: "Cardiología")
    Category.find_or_create_by!(name: "Neumología")
  end

  teardown do
    @csv_files.each(&:close!)
  end

  test "validate accepts a synthetic filled CSV and dry-run has no effects" do
    importer = ClinicalCaseCsvImporter.new(csv_file(synthetic_rows).path)
    assert_empty importer.validate

    assert_no_difference([ "ClinicalCase.count", "Question.count", "Answer.count" ]) do
      summary = importer.dry_run
      assert summary[:ok]
      assert_equal 1, summary[:cases]
      assert_equal 2, summary[:questions]
      assert_equal 1, summary[:create_cases]
      assert_equal 2, summary[:create_questions]
    end
  end

  test "import is idempotent, keeps cases pending and sets exactly one correct answer" do
    path = csv_file(synthetic_rows).path
    importer = ClinicalCaseCsvImporter.new(path)
    first = importer.import!
    assert_equal 1, first[:created_cases]
    assert_equal 2, first[:created_questions]

    clinical_case = ClinicalCase.find_by!(source_case_number: 1)
    assert clinical_case.pending?
    assert_equal "Titulo sintetico", clinical_case.name
    assert_equal "Cardiología", clinical_case.category.name

    questions = clinical_case.questions.order(:source_question_number)
    assert_equal [ "B", "D" ], questions.map { |q| q.answers.find(&:is_correct?)&.text }
    questions.each do |question|
      assert_equal 1, question.answers.where(is_correct: true).count
      assert_not question.needs_review
      assert question.key_confirmation_required
      assert question.answers.none?(&:suggested_correct)
    end

    # Por defecto, re-importar salta lo existente y no pisa ediciones.
    assert_no_difference([ "ClinicalCase.count", "Question.count", "Answer.count" ]) do
      second = ClinicalCaseCsvImporter.new(path).import!
      assert_equal 0, second[:updated_cases]
      assert_equal 2, second[:skipped_questions]
    end

    # Con update_existing solo cambian los campos de clave.
    ClinicalCase.find_by!(source_case_number: 1).update_columns(moderation_notes: "Nota del admin")
    explicit = ClinicalCaseCsvImporter.new(path, update_existing: true).import!
    assert_equal 1, explicit[:updated_cases]
    assert_equal "Nota del admin", ClinicalCase.find_by!(source_case_number: 1).moderation_notes
  end

  test "re-import never un-publishes a case" do
    path = csv_file(synthetic_rows).path
    ClinicalCaseCsvImporter.new(path).import!
    case_record = ClinicalCase.find_by!(source_case_number: 1)
    case_record.update!(status: :published)

    ClinicalCaseCsvImporter.new(path, update_existing: true).import!

    assert case_record.reload.published?, "el importador no debe despublicar"
  end

  test "validation rejects missing, duplicated and invalid keys before writing" do
    bad = synthetic_rows.deep_dup
    bad.first["correct_letter"] = ""
    bad.first["proposed_specialty"] = "Especialidad Inventada"
    bad.last["question_number"] = bad.first["question_number"] # repetida

    importer = ClinicalCaseCsvImporter.new(csv_file(bad).path)
    errors = importer.validate
    assert errors.any? { |e| e.include?("correct_letter") }
    assert errors.any? { |e| e.include?("especialidad") }
    assert errors.any? { |e| e.include?("repetida") }

    assert_no_difference([ "ClinicalCase.count", "Question.count" ]) do
      summary = importer.dry_run
      assert_not summary[:ok]
      assert_raises(ArgumentError) { importer.import! }
    end
  end

  test "duplicate detection normalizes whitespace in numeric keys" do
    rows = synthetic_rows.deep_dup
    rows.last["case_number"] = " 1 " # mismo caso que la primera fila
    rows.last["question_number"] = " 1 " # misma pregunta

    importer = ClinicalCaseCsvImporter.new(csv_file(rows).path)
    assert importer.validate.any? { |error| error.include?("repetida") }
  end

  test "lowercase correct letter, quotes and newlines inside cells are accepted" do
    rows = synthetic_rows.deep_dup
    rows.first["correct_letter"] = "b"
    rows.first["question_text"] = "Pregunta con \"comillas\" y\nsalto de linea"
    rows.first["option_A"] = "Opcion, con coma"

    importer = ClinicalCaseCsvImporter.new(csv_file(rows).path)
    assert_empty importer.validate
    importer.import!
    assert_equal "Opcion, con coma",
                 Question.find_by!(source_question_number: 1).answers.order(:id).first.text
  end

  test "a Latin-1 file returns a clean validation error instead of raising" do
    file = Tempfile.new([ "latin1", ".csv" ])
    latin = (HEADERS.join(",") + "\n1,Título,texto,Neumología,1,pregunta,A,B,C,D,B,\n").encode("ISO-8859-1")
    File.binwrite(file.path, latin)
    file.close

    importer = ClinicalCaseCsvImporter.new(file.path)
    assert importer.validate.any? { |error| error.include?("CSV ilegible") || error.include?("faltan columnas") }
    assert_not importer.dry_run[:ok]
  end

  test "files over the size cap are rejected before reading" do
    file = Tempfile.new([ "big", ".csv" ])
    file.write("a" * 100)
    file.close
    File.stubs(:size).with(file.path).returns(ClinicalCaseCsvImporter::MAX_BYTES + 1)

    importer = ClinicalCaseCsvImporter.new(file.path)
    assert importer.validate.any? { |error| error.include?("demasiado grande") }
  end

  test "a CSV without BOM and with headers is still readable" do
    importer = ClinicalCaseCsvImporter.new(csv_file(synthetic_rows, bom: false).path)
    assert_empty importer.validate
  end

  test "empty or malformed CSVs are rejected without writing" do
    empty = ClinicalCaseCsvImporter.new(csv_file([]).path)
    assert_not empty.dry_run[:ok]
    assert_no_difference("ClinicalCase.count") { assert_raises(ArgumentError) { empty.import! } }

    bad_headers = ClinicalCaseCsvImporter.new(csv_file(synthetic_rows, headers: HEADERS - [ "correct_letter" ]).path)
    assert_not bad_headers.dry_run[:ok]
  end

  test "SPECIALTIES stays in sync with MedicalSpecialties::LIST and validate accepts every specialty" do
    assert_equal MedicalSpecialties::LIST.map { |specialty| specialty[:name] },
                 ClinicalCaseCsvImporter::SPECIALTIES

    rows = MedicalSpecialties::NAMES.each_with_index.map do |specialty, index|
      {
        "case_number" => (index + 1).to_s,
        "proposed_title" => "Titulo sintetico #{index + 1}",
        "case_text" => "Caso sintetico de prueba #{index + 1}",
        "proposed_specialty" => specialty,
        "question_number" => "1",
        "question_text" => "Pregunta sintetica #{index + 1}",
        "option_A" => "A",
        "option_B" => "B",
        "option_C" => "C",
        "option_D" => "D",
        "correct_letter" => "A",
        "reviewer_notes" => ""
      }
    end

    importer = ClinicalCaseCsvImporter.new(csv_file(rows).path)
    assert_empty importer.validate
  end
end
