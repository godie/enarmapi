# frozen_string_literal: true

require "csv"

# Importa el CSV revisado por el medico de enarmapi#218. Valida TODO el archivo
# antes de escribir, es idempotente por (numero de caso, numero de pregunta) y
# deja los casos NUEVOS en pending. Por defecto salta lo que ya existe; solo
# actualiza con update_existing: true, y nunca cambia el status de un caso
# publicado. Nunca usa sugerencias de IA: la unica clave es correct_letter.
class ClinicalCaseCsvImporter
  MAX_BYTES = 10.megabytes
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

  def initialize(path, update_existing: false)
    @path = path
    @update_existing = update_existing
  end

  def validate
    @errors = []
    @rows = read_rows
    return @errors unless @rows

    first_row_of_case = {}
    @rows.each_with_index do |row, index|
      line = index + 2 # cabecera en la linea 1
      case_number = normalized_number(row["case_number"])
      question_number = normalized_number(row["question_number"])

      add(line, "numero de caso invalido") unless case_number
      add(line, "numero de pregunta invalido") unless question_number
      add(line, "falta el texto de la pregunta") if row["question_text"].to_s.strip.empty?
      %w[A B C D].each do |letter|
        add(line, "falta la opcion #{letter}") if row["option_#{letter}"].to_s.strip.empty?
      end
      letter = row["correct_letter"].to_s.strip.upcase
      add(line, "correct_letter debe ser A, B, C o D") unless %w[A B C D].include?(letter)

      # Solo las filas con clave de caso valida pueden iniciar un caso.
      next unless case_number && first_row_of_case[case_number].nil?

      first_row_of_case[case_number] = index
      specialty = row["proposed_specialty"].to_s.strip
      unless SPECIALTIES.any? { |name| name.casecmp?(specialty) }
        add(line, "especialidad no esta entre las 31 cargadas")
      end
      add(line, "falta el texto del caso") if row["case_text"].to_s.strip.empty?
      add(line, "falta el titulo propuesto") if row["proposed_title"].to_s.strip.empty?
    end

    seen = {}
    @rows.each_with_index do |row, index|
      case_number = normalized_number(row["case_number"])
      question_number = normalized_number(row["question_number"])
      next unless case_number && question_number

      key = [ case_number, question_number ]
      add(index + 2, "clave de pregunta repetida") if seen[key]
      seen[key] = true
    end

    @errors
  end

  def dry_run
    errors = validate
    return { ok: false, errors: errors } if errors.any?

    case_numbers = @rows.map { |r| normalized_number(r["case_number"]) }.uniq
    {
      ok: true,
      cases: case_numbers.size,
      questions: @rows.size,
      create_cases: case_numbers.count { |n| ClinicalCase.find_by(source_case_number: n).nil? },
      update_cases: case_numbers.count { |n| ClinicalCase.find_by(source_case_number: n).present? },
      create_questions: @rows.count { |r| find_question(r).nil? },
      update_questions: @rows.count { |r| find_question(r).present? }
    }
  end

  # Solo se llama tras validate/dry_run sin errores. Idempotente: por defecto
  # salta existentes; con update_existing actualiza solo campos de clave y
  # NUNCA el status (un caso publicado no vuelve a pending).
  def import!
    errors = validate
    raise ArgumentError, "CSV invalido: #{errors.first}" if errors.any?

    counts = { created_cases: 0, updated_cases: 0, created_questions: 0,
               updated_questions: 0, skipped_questions: 0 }
    ActiveRecord::Base.transaction do
      @rows.group_by { |r| normalized_number(r["case_number"]) }.each do |case_number, rows|
        first = rows.first
        existing = ClinicalCase.find_by(source_case_number: case_number)
        if existing && !@update_existing
          counts[:skipped_questions] += rows.size
          next
        end

        category = Category.where("LOWER(name) = ?", first["proposed_specialty"].to_s.strip.downcase).first
        raise ArgumentError, "especialidad no cargada en la base" if category.nil?

        clinical_case = existing || ClinicalCase.new(source_case_number: case_number)
        if clinical_case.new_record?
          clinical_case.status = :pending
          counts[:created_cases] += 1
        else
          counts[:updated_cases] += 1
        end
        # El status existente nunca se toca.
        clinical_case.assign_attributes(
          name: first["proposed_title"].to_s.strip,
          description: first["case_text"].to_s.strip,
          category: category
        )
        clinical_case.save!

        rows.each do |row|
          number = normalized_number(row["question_number"])
          question = Question.find_by(clinical_case: clinical_case, source_question_number: number)
          if question && !@update_existing
            counts[:skipped_questions] += 1
            next
          end
          question ||= Question.new(clinical_case: clinical_case, source_question_number: number)
          question.new_record? ? counts[:created_questions] += 1 : counts[:updated_questions] += 1

          question.assign_attributes(
            text: row["question_text"].to_s.strip,
            category: nil,
            needs_review: true, # se limpia al terminar, cuando ya hay clave
            key_confirmation_required: true
          )
          question.save!

          correct = row["correct_letter"].to_s.strip.upcase
          answers = question.answers.order(:id).to_a
          answers << question.answers.build while answers.size < 4
          question.confirming_key = true # unico escritor permitido de is_correct
          %w[A B C D].each_with_index do |letter, index|
            answers[index].assign_attributes(
              text: row["option_#{letter}"].to_s.strip,
              is_correct: letter == correct,
              suggested_correct: false
            )
            answers[index].save!
          end
          # Ninguna respuesta adicional (maybe >4) puede quedar como correcta.
          answers.drop(4).each { |answer| answer.update!(is_correct: false) }
          question.update!(needs_review: false)
        end
      end
    end

    counts
  end

  private

  def read_rows
    unless File.file?(@path)
      @errors << "archivo no encontrado"
      return nil
    end
    if File.size(@path) > MAX_BYTES
      @errors << "archivo demasiado grande"
      return nil
    end

    # Excel suele guardar en Latin-1/Windows-1252: se rechaza con error limpio
    # en vez de dejar que una excepcion de encoding rompa validate/dry_run.
    raw = File.binread(@path).sub(/\A\xEF\xBB\xBF/n, "")
    unless raw.dup.force_encoding("UTF-8").valid_encoding?
      @errors << "CSV ilegible (codificacion)"
      return nil
    end

    table = CSV.parse(raw.force_encoding("UTF-8"), headers: true)
    unless table.headers.present? && REQUIRED_HEADERS.all? { |h| table.headers.include?(h) }
      @errors << "faltan columnas requeridas"
      return nil
    end
    if table.empty?
      @errors << "el CSV no tiene filas"
      return nil
    end
    table.map(&:to_h)
  rescue CSV::MalformedCSVError, Encoding::InvalidByteSequenceError, ArgumentError => e
    @errors << "CSV ilegible (#{e.class})"
    nil
  rescue Errno::ENOENT
    @errors << "archivo no encontrado"
    nil
  end

  def normalized_number(value)
    text = value.to_s.strip
    text.match?(/\A[1-9]\d*\z/) ? text.to_i : nil
  end

  def find_question(row)
    clinical_case = ClinicalCase.find_by(source_case_number: normalized_number(row["case_number"]))
    return nil unless clinical_case

    Question.find_by(clinical_case: clinical_case,
                     source_question_number: normalized_number(row["question_number"]))
  end

  def add(line, message)
    @errors << "fila #{line}: #{message}"
  end
end
