class UserExamsController < ApplicationController
  before_action :authenticate_user!
  before_action :set_user_exam, only: [ :show, :update ]

  # GET /user_exams
  def index
    @user_exams = @current_user.user_exams.includes(:exam)
    render json: @user_exams, include: :exam
  end

  # GET /user_exams/1
  def show
    json = @user_exam.as_json(include: {
      exam: {
        include: {
          exam_questions: {
            include: {
              question: {
                include: :answers
              }
            }
          }
        }
      },
      user_exam_answers: {}
    })

    # Al resolver el simulacro no se le dice al jugador cual respuesta es la
    # correcta; el admin si lo ve (gestion).
    unless @current_user.admin?
      json["exam"]["exam_questions"].each do |eq|
        (eq["question"]["answers"] || []).each { |answer| answer.delete("is_correct") }
      end
    end

    render json: json
  end

  # POST /user_exams
  def create
    @exam = Exam.find(params[:exam_id])
    # Nunca se califica un examen con preguntas sin clave confirmada, tampoco
    # para el admin. Ver enarmapi#164.
    if @exam.exam_questions.count.zero? ||
       @exam.questions.where(needs_review: true).exists? || !@exam.key_confirmation_ok?
      return render json: { error: "Examen no disponible" }, status: :unprocessable_entity
    end
    # Un jugador no puede arrancar un examen desactivado; el admin si (pruebas).
    if !@exam.active && !@current_user.admin?
      return render json: { error: "Examen no disponible" }, status: :unprocessable_entity
    end

    @user_exam = @current_user.user_exams.build(exam: @exam, status: "in_progress", started_at: Time.current)

    if @user_exam.save
      render json: @user_exam, status: :created
    else
      render json: @user_exam.errors, status: :unprocessable_entity
    end
  end

  # PATCH/PUT /user_exams/1
  def update
    if @user_exam.status == "completed"
      return render json: { error: "Este examen ya ha sido completado" }, status: :unprocessable_entity
    end

    blocked = false
    ActiveRecord::Base.transaction do
      # Revisar DENTRO de la transaccion: el examen pudo cambiar despues de
      # iniciarse. Nunca se califican preguntas sin clave confirmada.
      if @user_exam.exam.exam_questions.count.zero? ||
         @user_exam.exam.questions.where(needs_review: true).exists? ||
         !@user_exam.exam.key_confirmation_ok?
        blocked = true
        raise ActiveRecord::Rollback
      end

      answers_params.each do |answer_param|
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

    if blocked
      return render json: { error: "Examen no disponible" }, status: :unprocessable_entity
    end

    # Unlock achievements
    unlocked_achievements = Achievements::UnlockService.new(@current_user).call

    render json: {
      user_exam: @user_exam,
      score: @user_exam.score,
      unlocked_achievements: unlocked_achievements.map { |ach| { id: ach.id, name: ach.name } }
    }
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue => e
    render json: { error: "Ocurrió un error al procesar el examen: #{e.message}" }, status: :internal_server_error
  end

  private

  def set_user_exam
    @user_exam = @current_user.user_exams.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Examen de usuario no encontrado" }, status: :not_found
  end

  def answers_params
    params.require(:answers).map do |answer_param|
      answer_param.permit(:exam_question_id, :answer_id)
    end
  end
end
