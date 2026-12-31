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

    attach_clinical_cases!(json)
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

      submitted_answers = answers || answers_params
      if submitted_answers.any?
        parsed_answers = parse_submitted_answers(submitted_answers)
        exam_question_ids = parsed_answers.map { |entry| entry[:exam_question_id] }.uniq
        answer_ids = parsed_answers.map { |entry| entry[:answer_id] }.uniq

        exam_questions_by_id = @user_exam.exam_questions.where(id: exam_question_ids).index_by(&:id)
        question_ids = exam_questions_by_id.values.map(&:question_id).uniq
        answers_by_question_and_id = Answer.where(id: answer_ids, question_id: question_ids)
                                           .index_by { |answer| [ answer.question_id, answer.id ] }

        now = Time.current
        rows = parsed_answers.map do |entry|
          exam_question = exam_questions_by_id[entry[:exam_question_id]]
          raise ActiveRecord::RecordNotFound, "Couldn't find ExamQuestion" unless exam_question

          answer = answers_by_question_and_id[[ exam_question.question_id, entry[:answer_id] ]]
          raise ActiveRecord::RecordNotFound, "Couldn't find Answer" unless answer

          {
            user_exam_id: @user_exam.id,
            exam_question_id: exam_question.id,
            answer_id: answer.id,
            is_correct: answer.is_correct?,
            points_earned: answer.is_correct? ? (exam_question.points || 1) : 0,
            created_at: now,
            updated_at: now
          }
        end

        UserExamAnswer.insert_all!(rows)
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
    scope = Current.user.user_exams
    if action_name == "show"
      scope = scope.includes(
        :user_exam_answers,
        exam: {
          exam_questions: {
            question: [ :answers, { clinical_case: { image_attachment: :blob } } ]
          }
        }
      )
    end
    @user_exam = scope.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Examen de usuario no encontrado" }, status: :not_found
  end

  def attach_clinical_cases!(json)
    exam_questions_json = json.dig("exam", "exam_questions")
    return unless exam_questions_json.is_a?(Array)

    questions_by_id = @user_exam.exam.exam_questions.each_with_object({}) do |exam_question, map|
      map[exam_question.question_id] = exam_question.question if exam_question.question
    end

    exam_questions_json.each do |exam_question_json|
      question_json = exam_question_json["question"]
      next unless question_json.is_a?(Hash)

      question = questions_by_id[question_json["id"]]
      question_json["clinical_case"] = clinical_case_payload(question&.clinical_case)
    end
  end

  def clinical_case_payload(clinical_case)
    return nil unless clinical_case && visible_to_current_user?(clinical_case)

    {
      "id" => clinical_case.id,
      "name" => clinical_case.name,
      "description" => clinical_case.description,
      "image_url" => clinical_case.image.attached? ? api_blob_url(clinical_case.image) : nil
    }
  end

  # El jugador solo ve el caso si esta publicado o es el autor; el admin ve todos.
  # El examen solo filtra visibilidad de preguntas, no de casos vinculados.
  def visible_to_current_user?(clinical_case)
    return true if Current.user.admin?

    clinical_case.published? || clinical_case.user_id == Current.user.id
  end

  def answers_params
    raw_answers = if params.key?(:answers) && params[:answers].is_a?(Array)
      params[:answers]
    else
      params.require(:answers)
    end
    unless raw_answers.is_a?(Array) &&
           raw_answers.all? { |entry| entry.is_a?(ActionController::Parameters) || entry.is_a?(Hash) }
      raise InvalidAnswersError, "Formato de respuestas inválido"
    end

    raw_answers.map do |answer_param|
      permitted = answer_param.is_a?(ActionController::Parameters) ? answer_param : ActionController::Parameters.new(answer_param)
      permitted.permit(:exam_question_id, :answer_id)
    end
  end

  def parse_submitted_answers(submitted_answers)
    submitted_answers.map do |answer_param|
      {
        exam_question_id: parse_record_id!(answer_param[:exam_question_id]),
        answer_id: parse_record_id!(answer_param[:answer_id])
      }
    end
  end

  def parse_record_id!(value)
    case value
    when Integer
      value
    when String
      Integer(value, 10)
    else
      raise ActiveRecord::RecordNotFound, "Invalid record ID"
    end
  rescue ArgumentError, TypeError
    raise ActiveRecord::RecordNotFound, "Invalid record ID"
  end
end
