require "base64"
require_relative "../services/generative_ai_service"

class AiController < ApplicationController
    MAX_PDF_SIZE = GenerativeAiService::MAX_PDF_SIZE
    ALLOWED_PDF_TYPE = GenerativeAiService::ALLOWED_PDF_TYPE

    before_action :authenticate_admin!
    before_action :ensure_ai_available

    rescue_from GenerativeAiService::NotConfigured, with: :render_not_configured

    def generate_question
        prompt = params[:prompt]
        response = GenerativeAiService.generate_question(prompt)
        render json: response
    end

    def generate_clinical_case
        prompt = params[:prompt]
        response = GenerativeAiService.generate_clinical_case(prompt)
        render json: response
    end

    def bulk_create_exam
        file = params[:file]
        category_id = params[:category_id]

        if file.nil? || category_id.nil?
            return render json: { error: "Archivo y categoría son requeridos" }, status: :bad_request
        end

        if (file_error = validate_uploaded_pdf(file))
            return render json: { error: file_error }, status: :unprocessable_content
        end

        parsed_data = GenerativeAiService.parse_pdf_to_exam(file)
        questions_data = import_questions(parsed_data)
        # La salida del modelo NUNCA fija is_correct: sin evidencia verificable
        # del documento, toda pregunta queda pendiente de revision humana.
        return render json: { error: "No se pudo importar el examen" }, status: :unprocessable_content unless questions_data

        ActiveRecord::Base.transaction do
            @exam = Exam.create!(name: parsed_data["exam_name"], category_id: category_id, active: false)
            cases = {}
            questions_data.each do |q_data|
                parent = q_data[1]
                if parent
                    cases[parent.object_id] ||= ClinicalCase.create!(
                        name: parent["name"], description: parent["description"], category_id: category_id
                    )
                end
                create_question_with_answers(q_data[0], cases[parent&.object_id], category_id)
            end
        end

        render json: @exam.as_json(include: {
            exam_questions: {
                include: {
                    question: {
                        include: [ :answers, :clinical_case ]
                    }
                }
            }
        }).merge("warnings" => { "needs_review_questions" => questions_data.size }), status: :created
    rescue GenerativeAiService::InvalidFile => e
        render json: { error: e.message }, status: :unprocessable_content
    rescue GenerativeAiService::NotConfigured => e
        # Por si la configuracion desaparece durante la peticion (#137/#223).
        render json: { error: e.message, available: false }, status: :service_unavailable
    rescue GenerativeAiService::ParseFailed
        render json: { error: GenerativeAiService::PARSE_ERROR_MESSAGE }, status: :unprocessable_content
    rescue StandardError => e
        # Nunca e.message: puede contener fragmentos del documento.
        Rails.logger.error "bulk_create_exam failed (#{e.class})"
        render json: { error: "No se pudo importar el examen" }, status: :unprocessable_content
    end

    private

    def validate_uploaded_pdf(file)
        unless file.respond_to?(:tempfile) || file.respond_to?(:to_io)
            return "El archivo debe ser un PDF válido"
        end

        io = file.respond_to?(:tempfile) ? file.tempfile : file.to_io
        return "El archivo debe ser un PDF válido" unless io.respond_to?(:read)

        byte_size = file.respond_to?(:size) ? file.size : (io.respond_to?(:size) ? io.size : nil)
        return "El archivo PDF está vacío" if byte_size.nil? || byte_size <= 0
        return "El archivo PDF no debe superar 15 MB" if byte_size > MAX_PDF_SIZE

        io.rewind if io.respond_to?(:rewind)
        detected_type = Marcel::MimeType.for(io)
        io.rewind if io.respond_to?(:rewind)

        return "El archivo debe ser un PDF válido" unless detected_type == ALLOWED_PDF_TYPE

        nil
    end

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
    def create_question_with_answers(q_data, clinical_case, category_id)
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
        @exam.exam_questions.create!(question: question, position: @exam.exam_questions.count + 1)
        question
    end

    # Solo sugerencias: letras A-D convertidas a indices de opcion. Nunca toca
    # is_correct ni needs_review. Reutilizable por otros importadores (#218).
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

    def render_not_configured
        render json: { error: GenerativeAiService::MESSAGE, available: false }, status: :service_unavailable
    end

    # Sin proveedor configurado la IA no esta disponible: 503 generico (#137/#223).
    def ensure_ai_available
        unless GenerativeAiService.configured?
            render json: { error: GenerativeAiService::MESSAGE, available: false }, status: :service_unavailable
        end
    end
end
