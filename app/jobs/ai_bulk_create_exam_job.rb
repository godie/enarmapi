class AiBulkCreateExamJob < ApplicationJob
  queue_as :ai

  def perform(ai_job_id)
    ai_job = claim_ai_job(ai_job_id, expected_kind: "bulk_create_exam")
    return unless ai_job

    category_id = ai_job_input(ai_job, "category_id")

    unless ai_job.source_file.attached?
      ai_job.mark_failed!("No se pudo importar el examen", error_status: 422)
      return
    end

    parsed_data = ai_job.source_file.open do |tempfile|
      GenerativeAiService.parse_pdf_to_exam(tempfile)
    end

    questions_data = import_questions(parsed_data)
    # La salida del modelo NUNCA fija is_correct: sin evidencia verificable
    # del documento, toda pregunta queda pendiente de revision humana.
    unless questions_data
      ai_job.mark_failed!("No se pudo importar el examen", error_status: 422)
      return
    end

    AiJob.transaction do
      exam = Exam.create!(name: parsed_data["exam_name"], category_id: category_id, active: false)
      cases = {}
      questions_data.each do |q_data|
        parent = q_data[1]
        if parent
          cases[parent.object_id] ||= ClinicalCase.create!(
            name: parent["name"], description: parent["description"], category_id: category_id
          )
        end
        create_question_with_answers(exam, q_data[0], cases[parent&.object_id], category_id)
      end

      payload = exam.as_json(include: {
        exam_questions: {
          include: {
            question: {
              include: [ :answers, :clinical_case ]
            }
          }
        }
      }).merge("warnings" => { "needs_review_questions" => questions_data.size })

      raise ActiveRecord::Rollback unless ai_job.reload.mark_completed!(payload)
    end
  rescue GenerativeAiService::InvalidFile => e
    ai_job&.mark_failed!(e.message, error_status: 422)
  rescue GenerativeAiService::NotConfigured => e
    ai_job&.mark_failed!(e.message, error_status: 503)
  rescue GenerativeAiService::ParseFailed
    ai_job&.mark_failed!(GenerativeAiService::PARSE_ERROR_MESSAGE, error_status: 422)
  rescue StandardError => e
    # Nunca e.message: puede contener fragmentos del documento.
    Rails.logger.error("bulk_create_exam failed (#{e.class})")
    ai_job&.mark_failed!("No se pudo importar el examen", error_status: 422)
  ensure
    ai_job&.source_file&.purge if ai_job&.source_file&.attached?
  end

  private

  # Aplana casos clinicos y preguntas sueltas, y valida el conjunto completo
  # antes de escribir nada: nada vacio, referencias unicas, >=2 opciones.
  def import_questions(parsed_data)
    return nil unless parsed_data.is_a?(Hash)

    entries = []
    Array(parsed_data["clinical_cases"]).each do |cc|
      Array(cc["questions"]).each { |q| entries << [ q, cc ] }
    end
    Array(parsed_data["standalone_questions"]).each { |q| entries << [ q, nil ] }
    return nil if entries.empty?

    refs = entries.map { |q, _cc| q.is_a?(Hash) ? q["key_ref"].to_s.strip : "" }
    return nil unless refs.all?(&:present?) && refs.uniq.size == refs.size

    entries.each do |q, _cc|
      return nil unless q.is_a?(Hash) && q["text"].is_a?(String) && q["text"].strip.present?

      answers = q["answers"]
      return nil unless answers.is_a?(Array) && answers.size >= 2 && answers.size <= 4
      return nil unless answers.all? { |a| a.is_a?(Hash) && a["text"].is_a?(String) && a["text"].strip.present? }
    end

    entries
  end

  def create_question_with_answers(exam, q_data, clinical_case, category_id)
    question = (clinical_case&.questions || Question).create!(
      text: q_data["text"],
      category_id: clinical_case ? nil : category_id,
      needs_review: true,
      key_confirmation_required: true,
      key_suggestion_justification: suggestion_text(q_data["suggestion_justification"])
    )
    suggested = suggested_indices(q_data)
    q_data["answers"].each_with_index do |a_data, index|
      question.answers.create!(
        text: a_data["text"],
        is_correct: false,
        suggested_correct: suggested.include?(index)
      )
    end
    exam.exam_questions.create!(question: question, position: exam.exam_questions.count + 1)
    question
  end

  def suggested_indices(q_data)
    letters = q_data["suggested_letters"]
    return [] unless letters.is_a?(Array)

    letters.filter_map do |letter|
      next unless letter.is_a?(String) && letter.strip.match?(/\A[A-D]\z/i)

      letter.strip.upcase.ord - "A".ord
    end.select { |index| index < Array(q_data["answers"]).size }.uniq
  end

  def suggestion_text(value)
    value.is_a?(String) ? value.strip.slice(0, 500) : nil
  end
end
