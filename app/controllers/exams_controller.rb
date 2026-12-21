class ExamsController < ApplicationController
  # El jugador necesita listar/ver examenes para el simulacro; el admin ve todo.
  before_action :authenticate_user!, only: [ :index, :show ]
  before_action :authenticate_admin!, except: [ :index, :show ]
  before_action :set_exam, only: [ :show, :update, :destroy, :confirm_answer_keys ]

  # GET /exams
  def index
    @exams = Exam.all
    @exams = @exams.where(category_id: params[:category_id]) if params[:category_id].present?
    # El jugador solo ve examenes activos; el admin ve todos.
    @exams = @exams.where(active: true) unless @current_user.admin?

    # Paginacion opt-in: sin ?page sigue siendo un array plano (contrato del
    # front). Con ?page devuelve el objeto paginado del resto del proyecto.
    if params[:page].present?
      page = @exams.paginate(pagination_params(default_per_page: 20))
      return render json: {
        current_page: page.current_page,
        per_page: page.per_page,
        total_entries: page.total_entries,
        exams: page.as_json(include: { exam_questions: { include: :question } })
      }
    end

    render json: @exams, include: { exam_questions: { include: :question } }
  end

  # GET /exams/1
  def show
    return render json: { error: "Exam not found" }, status: :not_found if !@current_user.admin? && !@exam.active

    render json: @exam, include: { exam_questions: { include: :question } }
  end

  # POST /exams
  def create
    @exam = Exam.new(exam_params)

    if @exam.save
      # Ruta relativa: `location:` con un modelo genera una URL absoluta que
      # puede fallar tras guardar (ver clinical_cases_controller#create).
      render json: @exam, status: :created, location: exam_path(@exam),
             include: { exam_questions: { include: :question } }
    else
      render json: @exam.errors, status: :unprocessable_entity
    end
  end

  # POST /exams/1/confirm_answer_keys
  # Via admin explicita para resolver la bandera: el admin ya marco a mano la
  # respuesta correcta (questions#update). Sin clave confirmada no se resuelve.
  # La publicacion (active) sigue siendo un paso separado. Ver enarmapi#164.
  def confirm_answer_keys
    confirmed = nil
    missing = []
    # Un solo lock cubre re-validacion y escritura de flags: dos confirmaciones
    # concurrentes no pueden pisarse ni confirmar un conjunto cambiado.
    @exam.with_lock do
      @exam.reload
      pending = @exam.questions.where(needs_review: true).to_a
      missing = pending.reject { |question| question.answers.where(is_correct: true).count == 1 }
      if missing.empty?
        pending.each { |question| question.update!(needs_review: false) }
        confirmed = pending.size
      end
    end

    if missing.any?
      return render json: {
        error: "Hay preguntas sin respuesta correcta confirmada",
        question_ids: missing.map(&:id)
      }, status: :unprocessable_entity
    end
    render json: { confirmed: confirmed, active: @exam.active }
  end

  # PATCH/PUT /exams/1
  def update
    if @exam.update(exam_params)
      render json: @exam, include: { exam_questions: { include: :question } }
    else
      render json: @exam.errors, status: :unprocessable_entity
    end
  end

  # DELETE /exams/1
  def destroy
    @exam.destroy
    head :no_content
  end

  private

  def set_exam
    @exam = Exam.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Exam not found" }, status: :not_found
  end

  def exam_params
    params.require(:exam).permit(
      :name,
      :description,
      :category_id,
      :active,
      :passing_score,
      :time_limit,
      exam_questions_attributes: [
        :id,
        :question_id,
        :points,
        :position,
        :_destroy # Allows removing exam_questions records
      ]
    )
  end
end
