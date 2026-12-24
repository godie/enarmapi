class V2AiController < ApplicationController
  MAX_FLASHCARDS = 20
  MAX_TOPIC_LENGTH = 200
  MAX_FLASHCARD_TEXT_LENGTH = 2000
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

  rate_limit to: RATE_LIMIT_REQUESTS,
    within: RATE_LIMIT_WINDOW,
    only: :generate_flashcards,
    store: RateLimitStoreProxy.new(self),
    by: -> { Current.user.id },
    with: -> { render json: { error: "Demasiadas solicitudes de generación. Intenta de nuevo más tarde." }, status: :too_many_requests }

  # POST /v2/ai/generate-flashcards
  # Genera flashcards con IA a partir de { topic, count, difficulty, save, specialty_id / specialtyId }.
  #
  # Contrato (b) de enarmapi#128: el frontend ya NO vuelve a guardar con
  # POST /v2/flashcards lo que este endpoint devuelve.
  #   save=true  (default) -> el backend guarda con status "waiting_approval"
  #                          y devuelve las flashcards ya guardadas.
  #   save=false -> devuelve sugerencias sin persistir, para que el usuario
  #                 las edite antes de guardarlas desde el formulario.
  #
  # Rol: cualquier usuario autenticado. Las tarjetas generadas quedan en
  # "waiting_approval" para revision por un admin.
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

    raw_suggestions = GenerativeAiService.generate_flashcards(topic, count, difficulty)
    suggestions = validate_and_bound_suggestions(raw_suggestions, count)

    render json: (persist? ? save_flashcards(suggestions, category_id: category&.id) : suggestions)
  rescue PendingCapExceeded
    render json: { error: pending_cap_error_message }, status: :unprocessable_content
  rescue InvalidGeneratedFlashcards => e
    Rails.logger.warn("generate_flashcards: invalid AI output - #{e.message}")
    render json: { error: "No se pudieron generar las flashcards" }, status: :unprocessable_content
  rescue GenerativeAiService::NotConfigured => e
    Rails.logger.info("generate_flashcards: servicio de IA no configurado")
    render json: { error: e.message, available: false }, status: :service_unavailable
  rescue StandardError => e
    # No filtrar e.message al cliente: puede incluir rutas o URLs del proveedor.
    Rails.logger.error("generate_flashcards: #{e.class} - #{e.message}")
    render json: { error: "No se pudieron generar las flashcards" }, status: :unprocessable_content
  end

  private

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

  def validate_and_bound_suggestions(raw_suggestions, max_count)
    raise InvalidGeneratedFlashcards, "expected non-empty array" unless raw_suggestions.is_a?(Array) && raw_suggestions.any?

    raw_suggestions.first(max_count).map do |item|
      raise InvalidGeneratedFlashcards, "expected hash item" unless item.is_a?(Hash)

      front = item["front"]
      back = item["back"]
      unless front.is_a?(String) && back.is_a?(String)
        raise InvalidGeneratedFlashcards, "expected string front and back"
      end

      front = front.strip
      back = back.strip
      if front.blank? || back.blank?
        raise InvalidGeneratedFlashcards, "blank front or back"
      end

      if front.length > MAX_FLASHCARD_TEXT_LENGTH || back.length > MAX_FLASHCARD_TEXT_LENGTH
        raise InvalidGeneratedFlashcards, "flashcard text exceeds #{MAX_FLASHCARD_TEXT_LENGTH} characters"
      end

      { "front" => front, "back" => back }
    end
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

  def save_flashcards(suggestions, category_id: nil)
    attributes_list = suggestions.map do |s|
      {
        front: s["front"],
        back: s["back"],
        category_id: category_id,
        status: "waiting_approval"
      }
    end

    Flashcard.create_for_user!(
      user: Current.user,
      attributes_list: attributes_list,
      enforce_pending_cap: true
    )
  end
end
