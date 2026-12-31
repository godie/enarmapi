class V2AiController < ApplicationController
  include AiJobAcceptance

  MAX_FLASHCARDS = 20
  MAX_TOPIC_LENGTH = 200
  MAX_FLASHCARD_TEXT_LENGTH = Flashcard::MAX_TEXT_LENGTH
  MAX_PENDING_FLASHCARDS_PER_USER = Flashcard::MAX_PENDING_PER_USER
  RATE_LIMIT_REQUESTS = 10
  RATE_LIMIT_WINDOW = 1.minute

  DIFFICULTY_MAP = {
    "facil" => "fácil",
    "fácil" => "fácil",
    "intermedio" => "intermedio",
    "dificil" => "difícil",
    "difícil" => "difícil"
  }.freeze

  PendingCapExceeded = Flashcard::PendingCapExceeded
  class InvalidGeneratedFlashcards < StandardError; end

  before_action :authenticate_user!
  rescue_from AiJobAcceptance::EnqueueUnavailable, with: :render_enqueue_unavailable

  rate_limit to: RATE_LIMIT_REQUESTS,
    within: RATE_LIMIT_WINDOW,
    only: :generate_flashcards,
    store: RateLimitStoreProxy.new(self),
    by: -> { Current.user.id },
    with: -> { render json: { error: "Demasiadas solicitudes de generación. Intenta de nuevo más tarde." }, status: :too_many_requests }

  # POST /v2/ai/generate-flashcards
  # Valida entradas sincronamente, encola AiGenerateFlashcardsJob y responde 202
  # con { job_id, status }. El resultado se consulta en GET /v2/ai/jobs/:id.
  #
  # Contrato (b) de enarmapi#128: el frontend ya NO vuelve a guardar con
  # POST /v2/flashcards lo que este endpoint devuelve.
  #   save=true  (default) -> el worker guarda con status "waiting_approval"
  #                          y entrega las flashcards ya guardadas.
  #   save=false -> entrega sugerencias sin persistir, para que el usuario
  #                 las edite antes de guardarlas desde el formulario.
  def generate_flashcards
    topic = params[:topic].to_s.strip
    return render json: { error: "El tema es obligatorio" }, status: :bad_request if topic.blank?

    if topic.length > MAX_TOPIC_LENGTH
      return render json: { error: "El tema no puede superar #{MAX_TOPIC_LENGTH} caracteres" }, status: :unprocessable_content
    end

    difficulty = normalized_difficulty
    if difficulty.nil?
      return render json: { error: "La dificultad debe ser fácil, intermedio o difícil" }, status: :unprocessable_content
    end

    raw_specialty_id = params[:specialty_id].presence || params[:specialtyId].presence
    category = resolve_category(raw_specialty_id)
    if raw_specialty_id.present? && category.nil?
      return render json: { error: "La especialidad seleccionada no es válida" }, status: :unprocessable_content
    end

    count = (params[:count].presence&.to_i || 5).clamp(1, MAX_FLASHCARDS)

    if persist? && pending_flashcard_cap_exceeded?(count)
      return render json: { error: pending_cap_error_message }, status: :unprocessable_content
    end

    unless GenerativeAiService.configured?
      Rails.logger.info("generate_flashcards: servicio de IA no configurado")
      return render json: { error: GenerativeAiService::MESSAGE, available: false }, status: :service_unavailable
    end

    ai_job = accept_ai_job(
      kind: "generate_flashcards",
      input_payload: {
        "topic" => topic, "count" => count, "difficulty" => difficulty,
        "save" => persist?, "category_id" => category&.id
      },
      job_class: AiGenerateFlashcardsJob
    )
    if ai_job.nil?
      return render json: { error: "No se pudo iniciar la generación" }, status: :bad_gateway
    end

    render json: { job_id: ai_job.id, status: ai_job.status }, status: :accepted
  end

  private

  def render_enqueue_unavailable
    render json: { error: "No se pudo iniciar la generación" }, status: :bad_gateway
  end

  def normalized_difficulty
    raw = params[:difficulty].to_s.strip
    return "intermedio" if raw.blank?

    DIFFICULTY_MAP[raw.downcase]
  end

  def pending_flashcard_cap_exceeded?(requested_count)
    Flashcard.pending_cap_exceeded?(Current.user, requested_count)
  end

  def pending_cap_error_message
    Flashcard.pending_cap_error_message
  end

  def resolve_category(raw_specialty_id)
    return nil if raw_specialty_id.blank?

    category_id = Integer(raw_specialty_id.to_s, 10)
    return nil unless category_id.positive?

    Category.find_by(id: category_id)
  rescue ArgumentError, TypeError
    nil
  end

  def persist?
    params[:save].to_s != "false"
  end
end
