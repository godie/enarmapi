require "base64"
require "digest"
require_relative "../services/generative_ai_service"

class AiController < ApplicationController
    include AiJobAcceptance

    MAX_PDF_SIZE = GenerativeAiService::MAX_PDF_SIZE
    ALLOWED_PDF_TYPE = GenerativeAiService::ALLOWED_PDF_TYPE

    before_action :authenticate_admin!
    before_action :ensure_ai_available

    rescue_from GenerativeAiService::NotConfigured, with: :render_not_configured
    rescue_from AiJobAcceptance::EnqueueUnavailable, with: :render_enqueue_unavailable

    def generate_question
        render_ai_acceptance(
            accept_ai_job(kind: "generate_question",
                          input_payload: { "prompt" => params[:prompt].to_s },
                          job_class: AiGenerateQuestionJob)
        )
    end

    def generate_clinical_case
        render_ai_acceptance(
            accept_ai_job(kind: "generate_clinical_case",
                          input_payload: { "prompt" => params[:prompt].to_s },
                          job_class: AiGenerateClinicalCaseJob)
        )
    end

    def bulk_create_exam
        file = params[:file]
        category_id = params[:category_id]

        if file.nil? || category_id.nil?
            return render json: { error: "Archivo y categoría son requeridos" }, status: :bad_request
        end

        result = UploadedFileValidator.call(
            file,
            allowed_types: GenerativeAiService::ALLOWED_PDF_TYPE,
            max_size: GenerativeAiService::MAX_PDF_SIZE,
            invalid_type_message: "El archivo debe ser un PDF válido",
            max_size_message: "El archivo PDF no debe superar 15 MB",
            empty_message: "El archivo PDF está vacío",
            require_readable: true,
            check_size_before_mime: true
        )
        if result.errors.any?
            return render json: { error: result.errors.first }, status: :unprocessable_content
        end

        file.rewind if file.respond_to?(:rewind)
        file_digest = Digest::SHA256.hexdigest(file.read)
        file.rewind if file.respond_to?(:rewind)
        filename = file.respond_to?(:original_filename) && file.original_filename.present? ? file.original_filename : "exam.pdf"

        ai_job = accept_ai_job(
            kind: "bulk_create_exam",
            input_payload: { "category_id" => category_id.to_i, "file_digest" => file_digest },
            job_class: AiBulkCreateExamJob,
            file: file, filename: filename, content_type: ALLOWED_PDF_TYPE
        )
        render_ai_acceptance(ai_job)
    end

    private

    def render_ai_acceptance(ai_job)
        if ai_job.nil?
            return render json: { error: "No se pudo iniciar la generación" }, status: :bad_gateway
        end

        render json: { job_id: ai_job.id, status: ai_job.status }, status: :accepted
    end

    def render_enqueue_unavailable
      render json: { error: "No se pudo iniciar la generación" }, status: :bad_gateway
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
