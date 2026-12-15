class V2AiController < ApplicationController
  before_action :authenticate_user!

  MAX_FLASHCARDS = 20

  # POST /v2/ai/generate-flashcards
  # Genera flashcards con IA a partir de { topic, count, difficulty, save }.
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
  #
  # shortcut: sin rate limiting por usuario; agregarlo si el endpoint se expone a trafico alto.
  def generate_flashcards
    topic = params[:topic].to_s.strip
    return render json: { error: "El tema es obligatorio" }, status: :bad_request if topic.blank?

    count = (params[:count].presence&.to_i || 5).clamp(1, MAX_FLASHCARDS)
    difficulty = params[:difficulty].presence || "intermedio"

    suggestions = GenerativeAiService.generate_flashcards(topic, count, difficulty)

    render json: (persist? ? save_flashcards(suggestions) : suggestions)
  rescue GenerativeAiService::NotConfigured => e
    Rails.logger.info("generate_flashcards: servicio de IA no configurado")
    render json: { error: e.message, available: false }, status: :service_unavailable
  rescue => e
    # No filtrar e.message al cliente: puede incluir rutas o URLs del proveedor.
    Rails.logger.error("generate_flashcards: #{e.class} - #{e.message}")
    render json: { error: "No se pudieron generar las flashcards" }, status: :unprocessable_entity
  end

  private

  def persist?
    params[:save].to_s != "false"
  end

  def save_flashcards(suggestions)
    suggestions.map do |s|
      flashcard = Flashcard.create!(
        front: s["front"],
        back: s["back"],
        status: "waiting_approval",
        user: Current.user
      )
      Current.user.user_flashcards.create!(flashcard: flashcard)
      flashcard
    end
  end
end
