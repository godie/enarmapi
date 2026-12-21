# frozen_string_literal: true

require "csv"

# Importa el CSV revisado por el medico de enarmapi#218. Valida TODO el archivo
# antes de escribir, es idempotente por (numero de caso, numero de pregunta) y
# deja los casos en pending. Nunca usa sugerencias de IA: la unica clave es la
# columna correct_letter, completada a mano por el revisor.
class ClinicalCaseCsvImporter
  SPECIALTIES = [
    "Medicina General", "Medicina de Urgencias", "Medicina Familiar", "Medicina Interna",
    "Pediatría", "Ginecología y Obstetricia", "Cirugía General", "Anestesiología",
    "Oftalmología", "Otorrinolaringología y Cirugía de Cabeza y Cuello", "Cardiología",
    "Neurología", "Neumología", "Dermatología", "Psiquiatría", "Geriatría",
    "Genética Médica", "Medicina de Rehabilitación", "Medicina de la Actividad Física y Deportiva",
    "Medicina Paliativa", "Audiología, Otoneurología y Foniatría",
    "Imagenología Diagnóstica y Terapéutica", "Anatomía Patológica", "Patología Clínica",
    "Medicina Nuclear e Imagenología Molecular", "Radio Oncología", "Medicina Legal",
    "Epidemiología", "Medicina Preventiva", "Medicina del Trabajo y Ambiental",
    "Calidad de la Atención Clínica"
  ].freeze

  REQUIRED_HEADERS = %w[
    case_number proposed_title case_text proposed_specialty question_number
    question_text option_A option_B option_C option_D correct_letter
  ].freeze

  def initialize(path)
    @path = path
  end

  # Todo lo que este mal, sin escribir nada.
  def validate
    @errors = []
    @rows = read_rows
    return @errors unless @rows

    # Los campos de caso (titulo, texto, especialidad) van solo en la primera
    # fila de cada caso; los de pregunta van en todas.
    first_row_of_case = {}
    @rows.each_with_index do |row, index|
      case_number = row["case_number"].to_s.strip
      first_row_of_case[case_number] ||= index
      line = index + 2 # cabecera en la linea 1

      add(line, "numero de caso invalido") unless positive_integer?(case_number)
      add(line, "numero de pregunta invalido") unless positive_integer?(row["question_number"])
      add(line, "falta el texto de la pregunta") if row["question_text"].to_s.strip.empty?
      %w[A B C D].each do |letter|
        add(line, "falta la opcion #{letter}") if row["option_#{letter}"].to_s.strip.empty?
      end
      letter = row["correct_letter"].to_s.strip.upcase
      add(line, "correct_letter debe ser A, B, C o D") unless %w[A B C D].include?(letter)

      next unless first_row_of_case[case_number] == index

      specialty = row["proposed_specialty"].to_s.strip
      unless SPECIALTIES.any? { |name| name.casecmp?(specialty) }
        add(line, "especialidad no esta entre las 31 cargadas")
      end
      add(line, "falta el texto del caso") if row["case_text"].to_s.strip.empty?
      add(line, "falta el titulo propuesto") if row["proposed_title"].to_s.strip.empty?
    end

    seen = {}
    @rows.each_with_index do |row, index|
      key = [ row["case_number"], row["question_number"] ]
      add(index + 2, "clave de pregunta repetida") if seen[key]
      seen[key] = true
    end

    @errors
  end

  # Resumen sin efectos: cuantos casos/preguntas se crearian o actualizarian.
  def dry_run
    errors = validate
    return { ok: false, errors: errors } if errors.any?

    case_numbers = @rows.map { |r| r["case_number"].to_i }.uniq
    {
      ok: true,
      cases: case_numbers.size,
      questions: @rows.size,
      create_cases: case_numbers.count { |number| existing_case(number).nil? },
      update_cases: case_numbers.count { |number| existing_case(number).present? },
      create_questions: @rows.count { |r| existing_question(r["case_number"], r["question_number"]).nil? },
      update_questions: @rows.count { |r| existing_question(r["case_number"], r["question_number"]).present? }
    }
  end

  # Solo se llama tras validate/dry_run sin errores. Idempotente.
  def import!
    errors = validate
    raise ArgumentError, "CSV invalido: #{errors.first}" if errors.any?

    created_cases = updated_cases = created_questions = updated_questions = 0
    ActiveRecord::Base.transaction do
      @rows.group_by { |r| r["case_number"].to_i }.each do |case_number, rows|
        first = rows.first
        category = Category.where("LOWER(name) = ?", first["proposed_specialty"].to_s.strip.downcase).first
        raise ArgumentError, "especialidad no cargada en la base" if category.nil?

        clinical_case = ClinicalCase.find_or_initialize_by(source_case_number: case_number)
        created_cases += 1 if clinical_case.new_record?
        updated_cases += 1 if clinical_case.persisted?
        clinical_case.assign_attributes(
          name: first["proposed_title"].to_s.strip,
          description: first["case_text"].to_s.strip,
          category: category,
          status: :pending # nunca publicar desde el importador
        )
        clinical_case.save!

        rows.each do |row|
          number = row["question_number"].to_i
          question = Question.find_or_initialize_by(
            clinical_case: clinical_case, source_question_number: number
          )
          created_questions += 1 if question.new_record?
          updated_questions += 1 if question.persisted?
          # Clave confirmada por el medico, no por IA: una sola correcta.
          question.assign_attributes(
            text: row["question_text"].to_s.strip,
            category: nil,
            needs_review: true, # se limpia al terminar, cuando ya hay clave
            key_confirmation_required: true
          )
          question.save!

          correct = row["correct_letter"].to_s.strip.upcase
          question.answers.build while question.answers.size < 4
          question.confirming_key = true # unico escritor permitido de is_correct
          %w[A B C D].each_with_index do |letter, index|
            answer = question.answers[index]
            answer.assign_attributes(
              text: row["option_#{letter}"].to_s.strip,
              is_correct: letter == correct,
              suggested_correct: false
            )
            answer.save!
          end
          question.update!(needs_review: false)
        end
      end
    end

    { created_cases: created_cases, updated_cases: updated_cases,
      created_questions: created_questions, updated_questions: updated_questions }
  end

  private

  def read_rows
    table = CSV.read(@path, headers: true, encoding: "bom|utf-8")
    unless REQUIRED_HEADERS.all? { |h| table.headers.include?(h) }
      @errors << "faltan columnas requeridas"
      return nil
    end
    if table.empty?
      @errors << "el CSV no tiene filas"
      return nil
    end
    table.map(&:to_h)
  rescue CSV::MalformedCSVError => e
    @errors << "CSV malformado (#{e.class})"
    nil
  rescue Errno::ENOENT
    @errors << "archivo no encontrado"
    nil
  end

  def positive_integer?(value)
    value.to_s.strip.match?(/\A[1-9]\d*\z/)
  end

  def existing_case(number)
    ClinicalCase.find_by(source_case_number: number.to_i)
  end

  def existing_question(case_number, question_number)
    clinical_case = existing_case(case_number)
    return nil unless clinical_case

    Question.find_by(clinical_case: clinical_case, source_question_number: question_number.to_i)
  end

  def add(line, message)
    @errors << "fila #{line}: #{message}"
  end
end
