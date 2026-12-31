class V2AdminController < ApplicationController
  before_action :authenticate_admin!

  # Registrado despues de authenticate_admin!: el limite es por admin autenticado.
  rate_limit to: 10, within: 1.minute, only: %i[update_ai_settings test_ai_settings],
    name: "admin_ai_settings", store: RATE_LIMIT_STORE_PROXY,
    by: -> { Current.user&.id }, with: RATE_LIMIT_RESPONSE

  INVALID_AI_SETTINGS_MESSAGE = "Configuración de IA inválida".freeze
  AI_TEST_PROMPT = 'Responde solo {"ok":true}'.freeze
  AI_TEST_OPEN_TIMEOUT = 5
  AI_TEST_READ_TIMEOUT = 8
  AI_TEST_MAX_RETRIES = 0

  # GET /v2/admin/clinical_cases/review_summary
  def clinical_cases_review_summary
    counts = ClinicalCase.group(:status).count
                         .transform_keys { |key| key.is_a?(Integer) ? ClinicalCase.statuses.key(key) : key.to_s }
    render json: {
      pending: counts["pending"] || 0,
      published: counts["published"] || 0,
      rejected: counts["rejected"] || 0
    }
  end

  # GET /v2/admin/ai_settings
  def ai_settings
    render json: ai_settings_json(AiSettings.instance)
  end

  # PUT /v2/admin/ai_settings
  def update_ai_settings
    settings = AiSettings.instance
    provider = params[:provider].to_s.strip.downcase.presence || settings.provider
    return render json: { error: INVALID_AI_SETTINGS_MESSAGE }, status: :unprocessable_content unless AiProvider::PROVIDERS.include?(provider)

    model = params[:model].to_s.strip.presence || settings.model.presence || AiProvider::DEFAULT_MODEL[provider]
    base_url = nil
    unless provider == "google"
      raw_base_url = params.key?(:base_url) ? params[:base_url].to_s.strip.presence : settings.base_url.presence
      base_url = AiSettings.effective_base_url_for(provider, raw_base_url)
    end

    raw_key = params[:api_key].to_s.strip
    clear_api_key = ActiveModel::Type::Boolean.new.cast(params[:clear_api_key])
    provider_changed = settings.provider != provider
    base_url_changed = settings.effective_base_url != base_url
    endpoint_changed = provider_changed || base_url_changed

    changed = []
    changed << "provider" if provider_changed
    changed << "base_url" if base_url_changed
    changed << "model" if settings.model != model

    if clear_api_key
      changed << "api_key" if settings.api_key_configured?
      settings.api_key = nil
    elsif raw_key.present?
      return render json: { error: INVALID_AI_SETTINGS_MESSAGE }, status: :unprocessable_content if !params[:api_key].is_a?(String) || raw_key.length > AiSettings::MAX_API_KEY_LENGTH

      changed << "api_key"
      settings.api_key = raw_key
    elsif endpoint_changed
      return render json: { error: INVALID_AI_SETTINGS_MESSAGE,
                            error_code: "ai_api_key_required_on_endpoint_change" },
                   status: :unprocessable_content
    elsif !settings.api_key_configured?
      return render json: { error: INVALID_AI_SETTINGS_MESSAGE }, status: :unprocessable_content
    end

    settings.provider = provider
    settings.base_url = base_url
    settings.model = model
    # Sin cambios no se reatribuye la ultima modificacion a otro admin.
    return render json: ai_settings_json(settings) if changed.empty?

    settings.updated_by_id = Current.user.id
    settings.last_changed_fields = changed.to_json

    if settings.save
      render json: ai_settings_json(settings)
    else
      render json: { error: INVALID_AI_SETTINGS_MESSAGE }, status: :unprocessable_content
    end
  rescue ActiveRecord::RecordNotUnique
    render json: { error: INVALID_AI_SETTINGS_MESSAGE }, status: :unprocessable_content
  end

  # POST /v2/admin/ai_settings/test — una completion minima fail-fast, sin reintentos ni ecos del proveedor.
  def test_ai_settings
    provider = AiProvider.from_active(
      open_timeout: AI_TEST_OPEN_TIMEOUT,
      read_timeout: AI_TEST_READ_TIMEOUT,
      max_retries: AI_TEST_MAX_RETRIES,
      total_timeout: AI_TEST_OPEN_TIMEOUT + AI_TEST_READ_TIMEOUT
    )
    AiProvider.parse_json(provider.generate_text(AI_TEST_PROMPT))
    render json: { ok: true, message: "Conexión con el proveedor de IA verificada" }
  rescue AiProvider::NotConfigured
    render json: { ok: false, message: AiProvider::NOT_CONFIGURED_MESSAGE }, status: :service_unavailable
  rescue StandardError => e
    Rails.logger.error "AI settings test failed (#{e.class})"
    render json: { ok: false, message: "No se pudo verificar el proveedor de IA" }, status: :service_unavailable
  end

  # GET /v2/admin/stats
  def stats
    start_of_day = Date.today.beginning_of_day
    subscriptions_today = Subscription.where("subscriptions.created_at >= ?", start_of_day)

    render json: {
      totalUsers: User.count,
      activeUsersToday: active_users_today(start_of_day),
      newSubscriptions: subscriptions_today.count,
      revenueToday: revenue_today(subscriptions_today),
      # Estado real de los servicios (no lo que muestre el front a mano).
      services: {
        ai: GenerativeAiService.configured?,
        stripe: StripeService.configured?
      }
    }
  end

  # GET /v2/admin/flashcards/pending — flashcards generadas por IA en espera
  def pending_flashcards
    cards = Flashcard.where(status: "waiting_approval").includes(:category, :user).order(:created_at, :id)
    render json: cards.map { |c| pending_flashcard_json(c) }
  end

  # POST /v2/admin/flashcards/:id/approve|reject
  def approve_flashcard
    moderate_flashcard("published")
  end

  def reject_flashcard
    moderate_flashcard("not_approved")
  end

  # POST /v2/admin/contributions/:id/approve|reject
  # Solo casos pendientes: las contribuciones ya moderadas responden 404 con
  # mensaje generico. Ver enarmapi#145.
  def approve_contribution
    moderate_contribution("published")
  end

  def reject_contribution
    moderate_contribution("rejected")
  end

  # PUT/PATCH /v2/admin/flashcards/:id
  def update_flashcard
    card = Flashcard.find_by(id: params[:id])
    return render json: { error: "Flashcard no encontrada" }, status: :not_found unless card

    raw_flashcard = params[:flashcard]
    if raw_flashcard.respond_to?(:key?) && raw_flashcard.key?(:rejection_reason)
      raw_reason = raw_flashcard[:rejection_reason]
      if !raw_reason.nil? && !raw_reason.is_a?(String)
        return render json: { errors: [ "El motivo de rechazo debe ser texto" ] }, status: :unprocessable_content
      end
    end

    if card.update(flashcard_params)
      render json: flashcard_json(card)
    else
      render json: { errors: card.errors.full_messages }, status: :unprocessable_content
    end
  end

  # DELETE /v2/admin/flashcards/:id
  # ?soft=true marca status "deleted" en vez de borrar la fila.
  def destroy_flashcard
    card = Flashcard.find_by(id: params[:id])
    return render json: { error: "Flashcard no encontrada" }, status: :not_found unless card

    if ActiveModel::Type::Boolean.new.cast(params[:soft])
      card.update!(status: "deleted")
      render json: flashcard_json(card)
    else
      card.destroy
      head :no_content
    end
  end

  # GET /v2/admin/question_contributions/pending — preguntas enviadas por jugadores en espera
  def pending_question_contributions
    questions = Question.pending
                        .includes(:answers, :user, :category, clinical_case: :category)
                        .order(:created_at, :id)
    render json: questions.map { |q| pending_question_contribution_json(q) }
  end

  def approve_question_contribution
    moderate_question_contribution("published")
  end

  def reject_question_contribution
    moderate_question_contribution("rejected")
  end

  private

  def ai_settings_json(settings)
    config = AiSettings.effective_config
    editor = User.find_by(id: settings.updated_by_id) if settings.persisted?
    {
      provider: settings.provider.presence || config&.dig(:provider),
      base_url: settings.base_url.presence || config&.dig(:base_url),
      model: settings.model.presence || config&.dig(:model),
      api_key_configured: config.present?,
      source: AiSettings.source,
      updated_at: settings.updated_at,
      updated_by: editor && { id: editor.id, username: editor.username }
    }
  end

  def flashcard_params
    params.require(:flashcard).permit(:front, :back, :category_id, :status, :tags, :rejection_reason)
  end

  def flashcard_json(card)
    {
      id: card.id,
      front: card.front,
      back: card.back,
      category_id: card.category_id,
      status: card.status,
      tags: card.tags,
      rejection_reason: card.rejection_reason
    }
  end

  def pending_flashcard_json(card)
    {
      id: card.id,
      front: card.front,
      back: card.back,
      status: card.status,
      category_id: card.category_id,
      category_name: card.category&.name,
      author: author_json(card.user),
      tags: card.tags,
      created_at: card.created_at
    }
  end

  def pending_question_contribution_json(question)
    category = question.effective_category
    {
      id: question.id,
      text: question.text,
      status: question.status,
      created_at: question.created_at,
      clinical_case_id: question.clinical_case_id,
      clinical_case_name: question.clinical_case&.name,
      category_id: category&.id,
      category_name: category&.name,
      author: author_json(question.user),
      answers: question.answers.sort_by(&:id).map do |answer|
        {
          id: answer.id,
          text: answer.text,
          description: answer.description,
          is_correct: answer.is_correct
        }
      end
    }
  end

  def author_json(user)
    return nil unless user

    { id: user.id, name: user.name, username: user.username }
  end

  def moderate_flashcard(status)
    result = nil
    Flashcard.transaction do
      card = Flashcard.lock.find_by(id: params[:id], status: "waiting_approval")
      if card.nil?
        result = :not_found
        next
      end

      attrs = { status: status }
      if status == "not_approved"
        raw_reason = params[:rejection_reason]
        unless raw_reason.is_a?(String) && raw_reason.strip.present?
          result = :missing_reason
          raise ActiveRecord::Rollback
        end
        attrs[:rejection_reason] = raw_reason.strip
      end

      if card.update(attrs)
        result = { id: card.id, status: card.status }
      else
        result = :invalid
      end
    end

    case result
    when :not_found
      render json: { error: "Flashcard no encontrada o ya moderada" }, status: :not_found
    when :missing_reason
      render json: { error: "El motivo de rechazo es obligatorio" }, status: :unprocessable_content
    when :invalid
      render json: { errors: [ "No se pudo completar la moderación" ] }, status: :unprocessable_content
    else
      render json: result
    end
  end

  def moderate_question_contribution(status)
    result = QuestionContributionModerator.call(
      question_id: params[:id], status: status,
      correct_answer_id: params[:correct_answer_id], rejection_reason: params[:rejection_reason]
    )

    case result.outcome
    when :not_found
      render json: { error: "Contribución no encontrada" }, status: :not_found
    when :invalid_key
      render json: { error: "La contribución no tiene una clave de respuesta válida", error_code: "invalid_key" },
             status: :unprocessable_content
    when :invalid
      render json: { errors: [ "No se pudo completar la moderación" ] }, status: :unprocessable_content
    else
      render json: { id: result.question.id, status: result.question.status }
    end
  end

  def moderate_contribution(status)
    result = nil
    ClinicalCase.transaction do
      # Bloqueo de fila: una segunda moderacion concurrente ya no ve pending.
      clinical_case = ClinicalCase.lock.find_by(id: params[:id], status: :pending)
      if clinical_case.nil?
        result = :not_found
        next
      end

      if status == "published" && !publishable_contribution?(clinical_case)
        result = :invalid_key
        raise ActiveRecord::Rollback
      end

      attrs = { status: status }
      attrs[:rejection_reason] = params[:rejection_reason].to_s.strip if status == "rejected"
      if clinical_case.update(attrs)
        result = { id: clinical_case.id, status: clinical_case.status }
      else
        result = :invalid
      end
    end

    case result
    when :not_found
      render json: { error: "Contribución no encontrada" }, status: :not_found
    when :invalid_key
      render json: { error: "La contribución no tiene una clave de respuesta válida", error_code: "invalid_key" },
             status: :unprocessable_content
    when :invalid
      render json: { errors: [ "No se pudo completar la moderación" ] }, status: :unprocessable_content
    else
      render json: result
    end
  end

  # No se publica nada sin claves confirmadas; la regla vive en ClinicalCase
  # para compartirla con la edicion de casos. Ver enarmapi#145.
  def publishable_contribution?(clinical_case)
    clinical_case.publishable?
  end

  # La tabla subscriptions no guarda importe; se toma del plan en StripeService.
  # Es una estimacion: lo suscrito hoy, no un cobro conciliado de Stripe.
  def revenue_today(subscriptions_today)
    subscriptions_today.sum { |s| StripeService.plan_amount(s.plan) }.round(2)
  end

  # No hay columna de ultimo login; "activo hoy" = respondio algo hoy.
  def active_users_today(start_of_day)
    User.joins(:user_answers)
        .where("user_answers.created_at >= ?", start_of_day)
        .distinct
        .count
  end
end
