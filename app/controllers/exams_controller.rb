class ExamsController < ApplicationController
  # El jugador necesita listar/ver examenes para el simulacro; el admin ve todo.
  before_action :authenticate_user!, only: [ :index, :show ]
  before_action :authenticate_admin!, except: [ :index, :show ]
  before_action :set_exam, only: [ :show, :update, :destroy, :confirm_answer_keys, :review_answer_keys ]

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

  # GET /exams/1/review_answer_keys
  # Vista de revision para el admin: sugerencias + justificacion al lado de
  # cada pregunta pendiente. Nunca se expone a jugadores. Ver enarmapi#232.
  def review_answer_keys
    questions = @exam.questions.where(needs_review: true).order(:id).map do |question|
      {
        id: question.id,
        text: question.text,
        key_suggestion_justification: question.key_suggestion_justification,
        answers: question.answers.order(:id).map do |answer|
          { id: answer.id, text: answer.text, suggested_correct: answer.suggested_correct }
        end
      }
    end
    render json: { exam_id: @exam.id, active: @exam.active, questions: questions }
  end

  # POST /exams/1/confirm_answer_keys
  # Unico punto que fija is_correct y limpia needs_review. El admin confirma o
  # corrige la sugerencia con exactamente una opcion por pregunta pendiente.
  # La publicacion (active) sigue siendo un paso separado. Ver #164 y #232.
  def confirm_answer_keys
    pending_map = {}
    invalid = []
    confirmed = 0

    @exam.with_lock do
      @exam.reload
      pending = @exam.questions.where(needs_review: true).to_a
      choices = confirmations_by_question

      pending.each do |question|
        chosen = choices[question.id]
        answer = question.answers.find_by(id: chosen) if chosen
        if answer.nil?
          invalid << question.id
          next
        end
        pending_map[question] = answer
      end

      if invalid.empty?
        pending_map.each do |question, answer|
          question.answers.where.not(id: answer.id).update_all(is_correct: false)
          answer.update!(is_correct: true)
          question.update!(needs_review: false)
        end
        confirmed = pending_map.size
      end
    end

    if invalid.any?
      return render json: {
        error: "Cada pregunta pendiente requiere exactamente una opción válida",
        question_ids: invalid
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

  # Exactamente una confirmacion por pregunta; duplicados o tipos raros se
  # descartan (quedan como pregunta sin opcion valida -> 422).
  def confirmations_by_question
    list = params[:confirmations]
    return {} unless list.is_a?(Array)

    pairs = list.filter_map do |entry|
      next unless entry.respond_to?(:[])

      [ entry[:question_id].to_i, entry[:answer_id] ]
    end
    pairs.group_by(&:first).each_with_object({}) do |(question_id, values), acc|
      acc[question_id] = values.first.last if values.size == 1
    end
  end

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
