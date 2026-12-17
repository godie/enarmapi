class ClinicalCasesController < ApplicationController
  before_action :authenticate_admin_or_player!, only: [ :index, :show, :create ]
  before_action :authenticate_admin!, except: [ :index, :show, :create ]
  before_action :set_clinical_case, only: %i[ show update destroy ]

  # before_action :authenticate_request
  def index
    page = params[:page]
    @cases = ClinicalCase.paginate(page: page).order(id: :desc)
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
    counts = Question.where(clinical_case_id: @cases.map(&:id)).group(:clinical_case_id).count
    cases_json = @cases.map { |c| c.as_json.merge("questions_count" => counts[c.id] || 0) }

    render json: { current_page: @cases.current_page, per_page: @cases.per_page, total_entries: @cases.total_entries, clinical_cases: cases_json }
  end

  def show
    unless visible_to_current_user?(@clinical_case)
      return render json: { error: "Caso no encontrado" }, status: :not_found
    end

    render json: @clinical_case, include: { questions: { include: :answers } }
  end

  def create
    clinical_case_params[:name] = "clinical_case_#{SecureRandom.hex(10)}" unless clinical_case_params[:name].present?
    @clinical_case = ClinicalCase.new(clinical_case_params)
    @clinical_case.user_id = @current_user.id if @current_user.present?

    # Force status to pending if user is not an admin
    @clinical_case.status = :pending unless @current_user.admin?

    if @clinical_case.save
      render json: @clinical_case, status: :created, location: @clinical_case, include: { questions: { include: :answers } }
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
    if @clinical_case.update(clinical_case_params)
      render json: @clinical_case, include: { questions: { include: :answers } }
    else
      render json: @clinical_case.errors, status: :unprocessable_entity
    end
  end

  private
  def set_clinical_case
    @clinical_case = ClinicalCase.find(params[:id])
  end

  # El admin ve cualquier caso; el jugador solo los publicados o los suyos.
  def visible_to_current_user?(clinical_case)
    return true if @current_user.admin?

    clinical_case.status == "published" || clinical_case.user_id == @current_user.id
  end

  def clinical_case_params
    params.require(:clinical_case).permit(
      :name, # Changed from title to name
      :description,
      :category_id,
      :status,
      :image,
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
