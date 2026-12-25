class ClinicalCasesController < ApplicationController
  # Datos de moderacion (autor y notas internas): SOLO para admin. Para el
  # jugador se omiten por privacidad (no debe ver quien propuso cada caso ni las
  # notas de moderacion). Ver enarmapi#190.
  MODERATION_FIELDS = [ :moderation_notes, :rejection_reason ].freeze
  INVALID_PUBLISH_MESSAGE = "El caso no tiene una clave de respuesta válida en todas sus preguntas".freeze

  before_action :authenticate_user!, only: [ :index, :show, :create, :upload_image, :create_question_contribution ]
  before_action :authenticate_admin!, except: [ :index, :show, :create, :upload_image, :create_question_contribution ]

  # El store por defecto (Rails.cache) es por proceso (memory_store): alcanza
  # con el único dyno actual de Render. Si la API escala horizontalmente,
  # cambiar a un store compartido (Solid Cache / Redis). Ver enarmapi#192.
  rate_limit to: 10, within: 1.hour, only: :create_question_contribution,
    by: -> { Current.user&.id },
    with: -> { render json: { error: "Demasiadas contribuciones. Intenta de nuevo más tarde." }, status: :too_many_requests }
  rate_limit to: 10, within: 1.hour, only: :create,
    name: "clinical_case_create",
    store: RATE_LIMIT_STORE_PROXY,
    unless: -> { Current.user&.admin? },
    by: -> { Current.user&.id },
    with: RATE_LIMIT_RESPONSE
  before_action :set_clinical_case, only: %i[ show update destroy upload_image ]

  # before_action :authenticate_request
  def index
    @cases = ClinicalCase.includes(:user).paginate(pagination_params).order(id: :desc)
    # El jugador solo ve casos publicados (los suyos, en cualquier estado, los
    # ve en /users/me/contributions). El admin ve todo y puede filtrar por status.
    @cases = @cases.where(status: :published) unless Current.user.admin?
    @cases = @cases.where(status: params[:status]) if Current.user.admin? && params[:status].present?
    if params[:category_id]
      @cases = @cases.where(category_id: params[:category_id])
    end
    if params[:q].present?
      query = "%#{params[:q].to_s.strip.downcase}%"
      @cases = @cases.where("LOWER(name) LIKE ?", query)
    end
    # Conteo de preguntas en una sola consulta agregada: el admin ve todas las
    # del caso (incluidas las pendientes de revision), el jugador solo publicadas.
    questions_scope = Current.user.admin? ? Question.all : Question.visible_to_players
    counts = questions_scope.where(clinical_case_id: @cases.map(&:id)).group(:clinical_case_id).count
    cases_json = @cases.map do |c|
      c.as_json(except: MODERATION_FIELDS)
       .merge("questions_count" => counts[c.id] || 0)
       .merge(admin_only_fields(c))
    end

    render json: { current_page: @cases.current_page, per_page: @cases.per_page, total_entries: @cases.total_entries, clinical_cases: cases_json }
  end

  def show
    unless visible_to_current_user?(@clinical_case)
      return render json: { error: "Caso no encontrado" }, status: :not_found
    end

    render json: clinical_case_json(@clinical_case)
  end

  # POST /clinical_cases/:id/image (multipart, campo `image`)
  # Solo admin o el autor del caso (unicamente mientras este pendiente). No toca los demas campos.
  def upload_image
    unless can_upload_image?(@clinical_case)
      return render json: { error: "No autorizado" }, status: :forbidden
    end

    file = params[:image]
    return render json: { error: "Imagen requerida" }, status: :bad_request if file.blank?

    validation = UploadedFileValidator.call(
      file,
      allowed_types: ClinicalCase::ALLOWED_IMAGE_TYPES,
      max_size: ClinicalCase::MAX_IMAGE_SIZE,
      invalid_type_message: "Image debe ser PNG o JPG",
      max_size_message: "Image no debe superar 5 MB"
    )
    if validation.errors.any?
      return render json: { errors: validation.errors }, status: :unprocessable_content
    end

    outcome = nil
    @clinical_case.with_lock do
      unless can_upload_image?(@clinical_case)
        outcome = :forbidden
        next
      end

      @clinical_case.image = file
      if @clinical_case.save
        outcome = :ok
      else
        outcome = :unprocessable_content
        raise ActiveRecord::Rollback
      end
    end

    case outcome
    when :forbidden
      render json: { error: "No autorizado" }, status: :forbidden
    when :ok
      render json: { id: @clinical_case.id, image_url: image_url(@clinical_case) }
    else
      render json: { errors: @clinical_case.errors.full_messages }, status: :unprocessable_content
    end
  end

  # POST /clinical_cases/:id/question_contributions
  # El jugador aporta una pregunta a un caso ya publicado. Queda pending con
  # todas las respuestas is_correct: false (nunca se fija clave desde la
  # contribucion ni desde IA). Ver enarmapi#192.
  def create_question_contribution
    @clinical_case = ClinicalCase.find(params[:id])
    unless @clinical_case.published?
      return render json: { error: "Caso no disponible" }, status: :not_found
    end

    raw = params[:question]
    unless raw.is_a?(Hash) || raw.is_a?(ActionController::Parameters)
      return render json: { error: "Datos de pregunta inválidos" }, status: :unprocessable_content
    end

    text = raw[:text]
    answer_items = normalized_contribution_answers(raw[:answers_attributes])
    unless text.is_a?(String) && text.strip.present? && text.strip.length <= 1000 &&
           answer_items && (2..4).cover?(answer_items.size) &&
           answer_items.all? { |value| value.is_a?(String) && value.strip.present? && value.strip.length <= 500 }
      return render json: { error: "Datos de pregunta inválidos" }, status: :unprocessable_content
    end

    question = @clinical_case.questions.build(
      text: text.strip, user: Current.user, status: :pending,
      needs_review: true, key_confirmation_required: true
    )
    answer_items.each { |value| question.answers.build(text: value.strip, is_correct: false) }

    if question.save
      render json: { id: question.id, clinical_case_id: @clinical_case.id, status: question.status },
             status: :created
    else
      render json: { errors: question.errors.full_messages }, status: :unprocessable_content
    end
  end

  def create
    if (image_errors = validate_case_image_param)
      return render json: { error: image_errors.join(", ") }, status: :unprocessable_content
    end

    attrs = clinical_case_params
    created = nil
    invalid_key = false
    ClinicalCase.transaction do
      created = ClinicalCase.create_for_user!(
        user: Current.user,
        attributes: attrs,
        enforce_pending_cap: !Current.user.admin?
      )
      if created.published? && !created.publishable?
        invalid_key = true
        raise ActiveRecord::Rollback
      end
    end

    if invalid_key
      return render json: { error: INVALID_PUBLISH_MESSAGE, error_code: "invalid_key" },
                     status: :unprocessable_content
    end

    @clinical_case = created

    # Ruta relativa a proposito: `location:` con un modelo genera una URL
    # ABSOLUTA (url_for) que puede fallar tras guardar si el host no se puede
    # resolver (p.ej. detras de un proxy), devolviendo 500 con el caso ya
    # creado. La ruta relativa no depende del host.
    render json: clinical_case_json(@clinical_case), status: :created,
           location: clinical_case_path(@clinical_case)
  rescue ClinicalCase::PendingCapExceeded => e
    render json: { error: e.message }, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid => e
    render json: e.record.errors, status: :unprocessable_content
  end

  def destroy
    @clinical_case.destroy
    head :no_content # Or any other appropriate response
  end

  def update
    if (image_errors = validate_case_image_param)
      return render json: { error: image_errors.join(", ") }, status: :unprocessable_content
    end

    # params[:clinical_case][:name] = "clinical_case_#{SecureRandom.hex(10)}" unless params[:clinical_case][:name].present?
    attrs = clinical_case_params
    reopen_invalid = false
    publish_invalid = false
    updated = @clinical_case.with_lock do
      # Reabrir solo desde rejected: una vista desactualizada no puede devolver
      # a pending un caso ya republicado. El enum admite nombre o valor entero.
      requested_status = ClinicalCase.statuses.key(attrs[:status]) || attrs[:status].to_s
      if requested_status == "pending" && !@clinical_case.rejected?
        reopen_invalid = true
        raise ActiveRecord::Rollback
      end
      saved = @clinical_case.update(attrs)
      # Toda edicion cuyo resultado quede publicado exige la misma clave unica
      # que la moderacion, se envie o no status en el payload.
      if saved && @clinical_case.published? && !@clinical_case.publishable?
        publish_invalid = true
        raise ActiveRecord::Rollback
      end
      saved
    end

    if reopen_invalid
      return render json: { error: "Solo se puede reabrir un caso rechazado", error_code: "invalid_transition" },
                     status: :unprocessable_content
    end

    if publish_invalid
      return render json: { error: INVALID_PUBLISH_MESSAGE, error_code: "invalid_key" },
                     status: :unprocessable_content
    end

    if updated
      render json: clinical_case_json(@clinical_case)
    else
      render json: @clinical_case.errors, status: :unprocessable_content
    end
  end

  private

  # Acepta Hash/Parameters (indexado) o Array; devuelve nil si la estructura
  # no es valida o si algun elemento no expone :text como cadena.
  def normalized_contribution_answers(answers)
    list = if answers.is_a?(Array)
             answers
    elsif answers.is_a?(Hash) || answers.is_a?(ActionController::Parameters)
             answers.values
    end
    return nil unless list

    list.map do |item|
      return nil unless item.is_a?(Hash) || item.is_a?(ActionController::Parameters)

      item[:text]
    end
  end

  def set_clinical_case
    @clinical_case = ClinicalCase.find(params[:id])
  end

  def clinical_case_json(clinical_case)
    questions = Current.user&.admin? ? clinical_case.questions : clinical_case.questions.visible_to_players
    answer_options = Answer.serialization_options(reveal_solution: Current.user&.admin?)
    json = clinical_case.as_json(except: MODERATION_FIELDS)
    json["questions"] = questions.includes(:answers).map { |q| q.as_json(include: { answers: answer_options }) }
    json.merge("image_url" => image_url(clinical_case)).merge(admin_only_fields(clinical_case))
  end

  def admin_only_fields(clinical_case)
    return {} unless Current.user&.admin?

    {
      "moderation_notes" => clinical_case.moderation_notes,
      "rejection_reason" => clinical_case.rejection_reason,
      "author" => author_json(clinical_case)
    }
  end

  # Autor del caso para la pantalla de moderacion (id/name/username). null si no
  # hay autor (casos antiguos sin user_id).
  def author_json(clinical_case)
    author = clinical_case.user
    return nil unless author

    { "id" => author.id, "name" => author.name, "username" => author.username }
  end

  def image_url(clinical_case)
    return nil unless clinical_case.image.attached?

    api_blob_url(clinical_case.image)
  end

  # El admin ve cualquier caso; el jugador solo los publicados o los suyos.
  def visible_to_current_user?(clinical_case)
    return true if Current.user.admin?

    clinical_case.status == "published" || clinical_case.user_id == Current.user.id
  end

  def can_upload_image?(clinical_case)
    Current.user.admin? || (clinical_case.user_id == Current.user.id && clinical_case.pending?)
  end

  def validate_case_image_param
    raw_case = params[:clinical_case]
    return nil unless raw_case.is_a?(Hash) || raw_case.is_a?(ActionController::Parameters)

    file = raw_case[:image]
    return nil if file.blank?

    validation = UploadedFileValidator.call(
      file,
      allowed_types: ClinicalCase::ALLOWED_IMAGE_TYPES,
      max_size: ClinicalCase::MAX_IMAGE_SIZE,
      invalid_type_message: "Image debe ser PNG o JPG",
      max_size_message: "Image no debe superar 5 MB"
    )
    validation.errors.any? ? validation.errors : nil
  end

  def clinical_case_params
    permitted = [
      :name, # Changed from title to name
      :description,
      :category_id,
      :image
    ]
    permitted.push(:status, *MODERATION_FIELDS) if Current.user&.admin?

    params.require(:clinical_case).permit(
      *permitted,
      questions_attributes: [
        :id,
        :_destroy,
        :text,
        # :explanation, # Removed as it's not an attribute of Question
        # :points,      # Removed as it's not an attribute of Question
        answers_attributes: [
          :id,
          :_destroy,
          :text,
          :is_correct,
          :description
        ]
      ]
    )
  end
end
