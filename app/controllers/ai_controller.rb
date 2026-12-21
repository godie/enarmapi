require "base64"
require_relative "../services/generative_ai_service"

class AiController < ApplicationController
    before_action :authenticate_admin!
    before_action :ensure_ai_available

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

        parsed_data = GenerativeAiService.parse_pdf_to_exam(file)
        @needs_review_count = 0
        @answer_key_text = parsed_data["answer_key_text"]

        ActiveRecord::Base.transaction do
            # Se crea inactivo: solo se activa si ninguna pregunta requiere
            # revision de clave. Ver enarmapi#164.
            @exam = Exam.create!(
                name: parsed_data["exam_name"],
                category_id: category_id,
                active: false
            )

            if parsed_data["clinical_cases"]
                parsed_data["clinical_cases"].each do |cc_data|
                    clinical_case = ClinicalCase.create!(
                        name: cc_data["name"],
                        description: cc_data["description"],
                        category_id: category_id
                    )

                    cc_data["questions"].each do |q_data|
                        question = create_question_with_answers(
                            clinical_case.questions, { text: q_data["text"] }, q_data
                        )

                        @exam.exam_questions.create!(
                            question: question,
                            position: @exam.exam_questions.count + 1
                        )
                    end
                end
            end

            if parsed_data["standalone_questions"]
                parsed_data["standalone_questions"].each do |q_data|
                    question = create_question_with_answers(
                        Question, { text: q_data["text"], category_id: category_id }, q_data
                    )

                    @exam.exam_questions.create!(
                        question: question,
                        position: @exam.exam_questions.count + 1
                    )
                end
            end

            @exam.update!(active: true) if @needs_review_count.zero?
        end

        render json: @exam.as_json(include: {
            exam_questions: {
                include: {
                    question: {
                        include: [ :answers, :clinical_case ]
                    }
                }
            }
        }).merge("warnings" => { "needs_review_questions" => @needs_review_count }), status: :created
    rescue GenerativeAiService::NotConfigured => e
        render json: { error: e.message, available: false }, status: :service_unavailable
    rescue GenerativeAiService::ParseFailed
        render json: { error: GenerativeAiService::PARSE_ERROR_MESSAGE }, status: :unprocessable_entity
    rescue StandardError => e
        # Nunca e.message: puede contener fragmentos del documento.
        Rails.logger.error "bulk_create_exam failed (#{e.class})"
        render json: { error: "No se pudo importar el examen" }, status: :unprocessable_entity
    end

    private

    # Un solo punto de persistencia para los dos tipos de pregunta: el resolver
    # decide la clave y nunca se adivina. Ver enarmapi#164.
    def create_question_with_answers(scope, attributes, q_data)
        result = AnswerKeyResolver.resolve(q_data, @answer_key_text)
        question = scope.create!(**attributes, needs_review: result[:status] == :needs_review)

        Array(q_data["answers"]).each_with_index do |a_data, index|
            question.answers.create!(
                text: a_data["text"],
                is_correct: result[:correct_indices].include?(index)
            )
        end

        @needs_review_count += 1 if result[:status] == :needs_review
        question
    end

    # Sin GOOGLE_API_KEY la IA no esta disponible. Se responde 503 con un
    # mensaje generico en vez de un error interno.
    def ensure_ai_available
        unless GenerativeAiService.configured?
            render json: { error: GenerativeAiService::MESSAGE, available: false }, status: :service_unavailable
        end
    end
end
