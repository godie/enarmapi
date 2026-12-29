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
    @exams = @exams.where(active: true) unless Current.user.admin?

    # Paginacion opt-in: sin ?page sigue siendo un array plano (contrato del
    # front). Con ?page devuelve el objeto paginado del resto del proyecto.
    if params[:page].present?
      page = @exams.paginate(pagination_params(default_per_page: 20))
      return render json: {
        current_page: page.current_page,
        per_page: page.per_page,
        total_entries: page.total_entries,
        exams: serialize_exams_index(page)
      }
    end

    render json: serialize_exams_index(@exams)
  end

  # GET /exams/1
  def show
    return render json: { error: "No se encontró el examen solicitado.", error_code: "record_not_found" }, status: :not_found if !Current.user.admin? && !@exam.active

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
      render json: @exam.errors, status: :unprocessable_content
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
    choices = confirmations_by_question
    return render json: { error: "Confirmaciones inválidas" }, status: :unprocessable_content if choices.nil?

    invalid = []
    confirmed = 0
    mismatch = false

    # Una sola transaccion para TODO el conjunto: locks en orden estable por id
    # y revalidacion completa ANTES de escribir. Cualquier invalida revierte.
    ActiveRecord::Base.transaction do
      @exam.lock!
      pending = @exam.questions.where(needs_review: true).order(:id).to_a
      if choices.keys.sort != pending.map(&:id).sort
        mismatch = true
        raise ActiveRecord::Rollback
      end

      # Orden estable: evita deadlocks entre examenes que comparten preguntas.
      pending.each(&:lock!)

      applied = pending.map do |question|
        answer = question.answers.find_by(id: choices[question.id])
        if answer.nil? || !question.needs_review?
          invalid << question.id
          nil
        else
          [ question, answer ]
        end
      end
      if invalid.any?
        raise ActiveRecord::Rollback
      end

      applied.each do |question, answer|
        question.confirming_key = true
        question.answers.where.not(id: answer.id).update_all(is_correct: false)
        answer.update!(is_correct: true)
        question.update!(needs_review: false)
      end
      confirmed = applied.size
    end

    if mismatch || invalid.any?
      return render json: {
        error: "Cada pregunta pendiente requiere exactamente una opción válida",
        question_ids: invalid
      }, status: :unprocessable_content
    end
    render json: { confirmed: confirmed, active: @exam.active }
  end

  # PATCH/PUT /exams/1
  def update
    if @exam.update(exam_params)
      render json: @exam, include: { exam_questions: { include: :question } }
    else
      render json: @exam.errors, status: :unprocessable_content
    end
  end

  # DELETE /exams/1
  def destroy
    @exam.destroy
    head :no_content
  end

  private

  # Estructura estricta: objetos con ids enteros positivos (o strings
  # decimales canonicos), un unico answer_id escalar por pregunta, sin
  # duplicados ni tipos anomalos. nil => entrada malformada (422).
  def confirmations_by_question
    list = params[:confirmations]
    return nil unless list.is_a?(Array)

    choices = {}
    list.each do |entry|
      return nil unless entry.is_a?(Hash) || entry.is_a?(ActionController::Parameters)

      question_id = canonical_id(entry[:question_id])
      answer_id = canonical_id(entry[:answer_id])
      return nil if question_id.nil? || answer_id.nil?
      return nil if choices.key?(question_id) # duplicado: una sola por pregunta

      choices[question_id] = answer_id
    end
    choices
  end

  def canonical_id(value)
    case value
    when Integer then value.positive? ? value : nil
    when String then value.match?(/\A[1-9]\d*\z/) ? value.to_i : nil
    end
  end

  def serialize_exams_index(records)
    records = records.to_a
    return [] if records.empty?

    counts = ExamQuestion.where(exam_id: records.map(&:id)).group(:exam_id).count
    records.map do |exam|
      exam.as_json.merge("questions_count" => counts[exam.id] || 0)
    end
  end

  def set_exam
    scope = action_name == "show" ? Exam.includes(exam_questions: :question) : Exam
    @exam = scope.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "No se encontró el examen solicitado.", error_code: "record_not_found" }, status: :not_found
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
