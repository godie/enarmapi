class ClinicalCasesController < ApplicationController
  # Datos de moderacion (autor y notas internas): SOLO para admin. Para el
  # jugador se omiten por privacidad (no debe ver quien propuso cada caso ni las
  # notas de moderacion). Ver enarmapi#190.
  MODERATION_FIELDS = [ :moderation_notes, :rejection_reason ].freeze

  before_action :authenticate_admin_or_player!, only: [ :index, :show, :create, :create_question_contribution ]
  before_action :authenticate_admin!, except: [ :index, :show, :create, :upload_image, :create_question_contribution ]
  before_action :authenticate_user!, only: [ :upload_image ]
  before_action :set_clinical_case, only: %i[ show update destroy upload_image ]

  # before_action :authenticate_request
  def index
    @cases = ClinicalCase.includes(:user).paginate(pagination_params).order(id: :desc)
    # El jugador solo ve casos publicados (los suyos, en cualquier estado, los
    # ve en /users/me/contributions). El admin ve todo y puede filtrar por status.
    @cases = @cases.where(status: :published) unless @current_user.admin?
    @cases = @cases.where(status: params[:status]) if @current_user.admin? && params[:status].present?
    if params[:category_id]
      @cases = @cases.where(category_id: params[:category_id])
    end
    if params[:q].present?
      query = "%#{params[:q].to_s.strip.downcase}%"
      @cases = @cases.where("LOWER(name) LIKE ?", query)
    end
    # Conteo de preguntas en una sola consulta agregada (evita N+1 en el admin).
    counts = Question.visible_to_players.where(clinical_case_id: @cases.map(&:id)).group(:clinical_case_id).count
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

    validation_errors = validate_uploaded_image(file)
    if validation_errors.any?
      return render json: { errors: validation_errors }, status: :unprocessable_entity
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
        outcome = :unprocessable_entity
        raise ActiveRecord::Rollback
      end
    end

    case outcome
    when :forbidden
      render json: { error: "No autorizado" }, status: :forbidden
    when :ok
      render json: { id: @clinical_case.id, image_url: image_url(@clinical_case) }
    else
      render json: { errors: @clinical_case.errors.full_messages }, status: :unprocessable_entity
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

    raw = params.require(:question)
    text = raw[:text]
    answers = raw[:answers_attributes]
    unless text.is_a?(String) && text.strip.present? &&
           answers.respond_to?(:values) && (2..4).cover?(answers.keys.size) &&
           answers.values.all? { |a| a[:text].is_a?(String) && a[:text].strip.present? }
      return render json: { error: "Datos de pregunta inválidos" }, status: :unprocessable_entity
    end

    question = @clinical_case.questions.build(
      text: text.strip, user: @current_user, status: :pending,
      needs_review: true, key_confirmation_required: true
    )
    answers.values.each { |a| question.answers.build(text: a[:text].strip, is_correct: false) }

    if question.save
      render json: { id: question.id, clinical_case_id: @clinical_case.id, status: question.status },
             status: :created
    else
      render json: { errors: question.errors.full_messages }, status: :unprocessable_entity
    end
  end

  def create
    clinical_case_params[:name] = "clinical_case_#{SecureRandom.hex(10)}" unless clinical_case_params[:name].present?
    @clinical_case = ClinicalCase.new(clinical_case_params)
    @clinical_case.user_id = @current_user.id if @current_user.present?

    # Force status to pending if user is not an admin
    @clinical_case.status = :pending unless @current_user.admin?

    if @clinical_case.save
      # Ruta relativa a proposito: `location:` con un modelo genera una URL
      # ABSOLUTA (url_for) que puede fallar tras guardar si el host no se puede
      # resolver (p.ej. detras de un proxy), devolviendo 500 con el caso ya
      # creado. La ruta relativa no depende del host.
      render json: clinical_case_json(@clinical_case), status: :created,
             location: clinical_case_path(@clinical_case)
    else
      render json: @clinical_case.errors, status: :unprocessable_entity
    end
  end

  def destroy
    @clinical_case.destroy
    head :no_content # Or any other appropriate response
  end

  def update
    # params[:clinical_case][:name] = "clinical_case_#{SecureRandom.hex(10)}" unless params[:clinical_case][:name].present?
    updated = @clinical_case.with_lock do
      @clinical_case.update(clinical_case_params)
    end

    if updated
      render json: clinical_case_json(@clinical_case)
    else
      render json: @clinical_case.errors, status: :unprocessable_entity
    end
  end

  private
  def set_clinical_case
    @clinical_case = ClinicalCase.find(params[:id])
  end

  def clinical_case_json(clinical_case)
    questions = @current_user&.admin? ? clinical_case.questions : clinical_case.questions.visible_to_players
    json = clinical_case.as_json(except: MODERATION_FIELDS)
    json["questions"] = questions.includes(:answers).map { |q| q.as_json(include: :answers) }
    json.merge("image_url" => image_url(clinical_case)).merge(admin_only_fields(clinical_case))
  end

  def admin_only_fields(clinical_case)
    return {} unless @current_user&.admin?

    { "moderation_notes" => clinical_case.moderation_notes, "author" => author_json(clinical_case) }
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

    rails_blob_url(clinical_case.image, host: request.base_url)
  rescue StandardError
    nil
  end

  # El admin ve cualquier caso; el jugador solo los publicados o los suyos.
  def visible_to_current_user?(clinical_case)
    return true if @current_user.admin?

    clinical_case.status == "published" || clinical_case.user_id == @current_user.id
  end

  def can_upload_image?(clinical_case)
    @current_user.admin? || (clinical_case.user_id == @current_user.id && clinical_case.pending?)
  end

  def validate_uploaded_image(file)
    unless file.respond_to?(:tempfile) || file.respond_to?(:to_io)
      return [ "Image debe ser PNG o JPG" ]
    end

    io = file.respond_to?(:tempfile) ? file.tempfile : file.to_io
    io.rewind if io.respond_to?(:rewind)
    detected_type = Marcel::MimeType.for(io)
    io.rewind if io.respond_to?(:rewind)

    errors = []
    unless ClinicalCase::ALLOWED_IMAGE_TYPES.include?(detected_type)
      errors << "Image debe ser PNG o JPG"
    end

    byte_size = file.respond_to?(:size) ? file.size : io.size
    if byte_size > ClinicalCase::MAX_IMAGE_SIZE
      errors << "Image no debe superar 5 MB"
    end

    errors
  end

  def clinical_case_params
    permitted = [
      :name, # Changed from title to name
      :description,
      :category_id,
      :image
    ]
    permitted.push(:status, *MODERATION_FIELDS) if @current_user&.admin?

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
