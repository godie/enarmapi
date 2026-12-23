class UserExamsController < ApplicationController
  class InvalidAnswersError < StandardError; end

  before_action :authenticate_user!
  before_action :set_user_exam, only: [ :show, :update ]

  # GET /user_exams
  def index
    @user_exams = Current.user.user_exams.includes(:exam)
    render json: @user_exams, include: :exam
  end

  # GET /user_exams/1
  def show
    reveal_solution = Current.user.admin? || @user_exam.status == "completed"
    json = @user_exam.as_json(include: {
      exam: {
        include: {
          exam_questions: {
            include: {
              question: {
                include: {
                  answers: Answer.serialization_options(reveal_solution: reveal_solution)
                }
              }
            }
          }
        }
      },
      user_exam_answers: {}
    })

    render json: json
  end

  # POST /user_exams
  def create
    @exam = Exam.find(params[:exam_id])
    # Nunca se califica un examen con preguntas sin clave confirmada, tampoco
    # para el admin. Ver enarmapi#164.
    if !@exam.exam_questions.exists? ||
       @exam.questions.not_visible_to_players.exists? || !@exam.key_confirmation_ok?
      return render json: { error: "Examen no disponible" }, status: :unprocessable_content
    end
    # Un jugador no puede arrancar un examen desactivado; el admin si (pruebas).
    if !@exam.active && !Current.user.admin?
      return render json: { error: "Examen no disponible" }, status: :unprocessable_content
    end

    @user_exam = Current.user.user_exams.build(exam: @exam, status: "in_progress", started_at: Time.current)

    if @user_exam.save
      render json: @user_exam, status: :created
    else
      render json: @user_exam.errors, status: :unprocessable_content
    end
  end

  # PATCH/PUT /user_exams/1
  def update
    # Validar antes de adquirir el bloqueo de fila: un payload invalido no
    # debe mantener bloqueada la fila del examen y se reporta primero aunque el
    # examen ya este completado o no este disponible. Si falta :answers se
    # conserva el orden previo de validaciones dentro del bloqueo.
    answers = answers_params if params[:answers].present?
    already_completed = false
    blocked = false

    @user_exam.with_lock do
      if @user_exam.status == "completed"
        already_completed = true
        raise ActiveRecord::Rollback
      end

      # Revisar DENTRO de la transaccion: el examen pudo cambiar despues de
      # iniciarse. Nunca se califican preguntas sin clave confirmada.
      if !@user_exam.exam.exam_questions.exists? ||
         @user_exam.exam.questions.not_visible_to_players.exists? ||
         !@user_exam.exam.key_confirmation_ok?
        blocked = true
        raise ActiveRecord::Rollback
      end

      (answers || answers_params).each do |answer_param|
        exam_question = @user_exam.exam_questions.find(answer_param[:exam_question_id])
        answer = exam_question.question.answers.find(answer_param[:answer_id])

        points_earned = answer.is_correct? ? (exam_question.points || 1) : 0

        @user_exam.user_exam_answers.create!(
          exam_question: exam_question,
          answer: answer,
          is_correct: answer.is_correct?,
          points_earned: points_earned
        )
      end

      @user_exam.update!(
        status: "completed",
        completed_at: Time.current,
        score: @user_exam.calculate_score
      )
    end

    if already_completed
      return render json: { error: "Este examen ya ha sido completado" }, status: :unprocessable_content
    end

    if blocked
      return render json: { error: "Examen no disponible" }, status: :unprocessable_content
    end

    # Unlock achievements
    unlocked_achievements = Achievements::UnlockService.new(Current.user).call

    render json: {
      user_exam: @user_exam,
      score: @user_exam.score,
      unlocked_achievements: unlocked_achievements.map { |ach| { id: ach.id, name: ach.name } }
    }
  rescue InvalidAnswersError => e
    render json: { error: e.message, error_code: "invalid_answers" }, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.warn("#{self.class}##{action_name}: #{e.class} - #{e.message}")
    render json: { error: "No se pudieron guardar las respuestas del examen.", error_code: "validation_failed" }, status: :unprocessable_content
  rescue ActiveRecord::RecordNotUnique
    render json: { error: "Respuesta duplicada para una pregunta de este examen", error_code: "duplicate_answer" }, status: :unprocessable_content
  end

  private

  def set_user_exam
    @user_exam = Current.user.user_exams.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Examen de usuario no encontrado" }, status: :not_found
  end

  def answers_params
    raw_answers = params.require(:answers)
    unless raw_answers.is_a?(Array) &&
           raw_answers.all? { |entry| entry.is_a?(ActionController::Parameters) || entry.is_a?(Hash) }
      raise InvalidAnswersError, "Formato de respuestas inválido"
    end

    raw_answers.map do |answer_param|
      permitted = answer_param.is_a?(ActionController::Parameters) ? answer_param : ActionController::Parameters.new(answer_param)
      permitted.permit(:exam_question_id, :answer_id)
    end
  end
end
