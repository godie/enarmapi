class UserExamsController < ApplicationController
  class InvalidAnswersError < StandardError; end
  class InvalidProgressError < StandardError; end

  before_action :authenticate_user!
  before_action :set_user_exam, only: [ :show, :update, :progress ]

  # GET /user_exams
  def index
    now = Time.current
    @user_exams = @current_user.user_exams
      .includes(exam: [ :category, :exam_questions ], user_exam_answers: [])
      .order(updated_at: :desc, id: :desc)

    payload = @user_exams.map do |ue|
      questions_count = ue.exam.exam_questions.size
      answered_count = ue.status == "completed" ? ue.user_exam_answers.size : ue.normalized_draft_answers.size

      ue.as_json(include: { exam: { include: { category: { only: [ :id, :name ] } } } }).merge(
        "draft_answers" => ue.normalized_draft_answers,
        "flagged_question_ids" => ue.normalized_flagged_question_ids,
        "questions_count" => questions_count,
        "answered_count" => answered_count,
        "expires_at" => ue.expires_at&.iso8601,
        "remaining_seconds" => ue.status == "in_progress" ? ue.remaining_seconds(now) : 0,
        "expired" => ue.status == "in_progress" ? ue.expired?(now) : false
      )
    end

    render json: payload
  end

  # GET /user_exams/1
  def show
    now = Time.current
    completed = @user_exam.status == "completed"
    reveal_solution = @current_user.admin? || completed
    json = @user_exam.as_json(include: {
      exam: {
        include: {
          category: { only: [ :id, :name ] },
          exam_questions: {
            include: {
              question: {
                include: {
                  category: { only: [ :id, :name ] },
                  answers: Answer.serialization_options(reveal_solution: reveal_solution)
                }
              }
            }
          }
        }
      },
      user_exam_answers: {}
    })

    json["draft_answers"] = @user_exam.normalized_draft_answers
    json["flagged_question_ids"] = @user_exam.normalized_flagged_question_ids
    json["expires_at"] = @user_exam.expires_at&.iso8601
    json["remaining_seconds"] = completed ? 0 : @user_exam.remaining_seconds(now)
    json["expired"] = completed ? false : @user_exam.expired?(now)
    json["server_time"] = now.iso8601

    if completed
      json.merge!(completed_summary_payload(@user_exam))
    end

    render json: json
  end

  # POST /user_exams
  def create
    @exam = Exam.find(params[:exam_id])
    # Nunca se califica un examen con preguntas sin clave confirmada, tampoco
    # para el admin. Ver enarmapi#164.
    if !@exam.exam_questions.exists? ||
       @exam.questions.not_visible_to_players.exists? || !@exam.key_confirmation_ok?
      return render json: { error: "Examen no disponible" }, status: :unprocessable_entity
    end
    # Un jugador no puede arrancar un examen desactivado; el admin si (pruebas).
    if !@exam.active && !@current_user.admin?
      return render json: { error: "Examen no disponible" }, status: :unprocessable_entity
    end

    @user_exam = @current_user.user_exams.build(
      exam: @exam,
      status: "in_progress",
      started_at: Time.current,
      draft_answers: {},
      flagged_question_ids: [],
      current_question_index: 0,
      elapsed_seconds: 0
    )

    if @user_exam.save
      render json: @user_exam.as_json.merge(
        "expires_at" => @user_exam.expires_at&.iso8601,
        "remaining_seconds" => @user_exam.remaining_seconds
      ), status: :created
    else
      render json: @user_exam.errors, status: :unprocessable_entity
    end
  end

  # PATCH /user_exams/1/progress
  def progress
    already_completed = false
    expired = false
    now = Time.current

    @user_exam.with_lock do
      if @user_exam.status == "completed"
        already_completed = true
        raise ActiveRecord::Rollback
      end

      if @user_exam.expired?(now)
        expired = true
        raise ActiveRecord::Rollback
      end

      updates = {}
      exam_questions_by_id = @user_exam.exam_questions.includes(question: :answers).index_by(&:id)

      if params.key?(:answers)
        updates[:draft_answers] = normalize_draft_answers_param(params[:answers], exam_questions_by_id)
      end

      if params.key?(:flagged_question_ids)
        updates[:flagged_question_ids] = normalize_flagged_ids_param(params[:flagged_question_ids], exam_questions_by_id)
      end

      if params.key?(:current_question_index)
        idx = parse_non_negative_integer(params[:current_question_index], "Índice de pregunta inválido")
        max_idx = [ exam_questions_by_id.size - 1, 0 ].max
        updates[:current_question_index] = [ idx, max_idx ].min
      end

      if params.key?(:elapsed_seconds)
        client_elapsed = parse_non_negative_integer(params[:elapsed_seconds], "Tiempo transcurrido inválido")
        updates[:elapsed_seconds] = [ client_elapsed, @user_exam.server_elapsed_seconds(now) ].max
      end

      @user_exam.update!(updates) if updates.any?
    end

    if already_completed
      return render json: { error: "Este examen ya ha sido completado" }, status: :unprocessable_entity
    end

    if expired
      return render json: {
        error: "El tiempo del simulacro ha expirado",
        expired: true,
        remaining_seconds: 0
      }, status: :unprocessable_entity
    end

    render json: {
      id: @user_exam.id,
      status: @user_exam.status,
      draft_answers: @user_exam.normalized_draft_answers,
      flagged_question_ids: @user_exam.normalized_flagged_question_ids,
      current_question_index: @user_exam.current_question_index,
      elapsed_seconds: @user_exam.elapsed_seconds,
      started_at: @user_exam.started_at&.iso8601,
      expires_at: @user_exam.expires_at&.iso8601,
      remaining_seconds: @user_exam.remaining_seconds(now),
      saved_at: now.iso8601
    }
  rescue InvalidAnswersError, InvalidProgressError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  # PATCH/PUT /user_exams/1
  def update
    already_completed = false
    blocked = false
    now = Time.current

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
        completed_at: now,
        elapsed_seconds: @user_exam.server_elapsed_seconds(now),
        score: @user_exam.calculate_score
      )
    end

    if already_completed
      return render json: { error: "Este examen ya ha sido completado" }, status: :unprocessable_entity
    end

    if blocked
      return render json: { error: "Examen no disponible" }, status: :unprocessable_entity
    end

    # Unlock achievements
    unlocked_achievements = Achievements::UnlockService.new(@current_user).call
    summary = completed_summary_payload(@user_exam)

    render json: {
      user_exam: @user_exam,
      score: @user_exam.score,
      unlocked_achievements: unlocked_achievements.map { |ach| { id: ach.id, name: ach.name } }
    }.merge(summary)
  rescue InvalidAnswersError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordNotUnique
    render json: { error: "Respuesta duplicada para una pregunta de este examen" }, status: :unprocessable_entity
  end

  private

  def set_user_exam
    @user_exam = @current_user.user_exams.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Examen de usuario no encontrado" }, status: :not_found
  end

  def completed_summary_payload(user_exam)
    results = user_exam.graded_results
    correct_count = results.count { |r| r[:is_correct] }
    unanswered_count = results.count { |r| r[:unanswered] }
    total_questions = results.size
    max_score = results.sum { |r| r[:points] }

    {
      "results" => results,
      "correct_answers_count" => correct_count,
      "incorrect_answers_count" => total_questions - correct_count,
      "unanswered_count" => unanswered_count,
      "total_questions" => total_questions,
      "max_score" => max_score
    }
  end

  def answers_params
    if params.key?(:answers)
      raw_answers = params[:answers]
    else
      raw_answers = @user_exam.normalized_draft_answers.map do |eq_id, ans_id|
        { exam_question_id: eq_id.to_i, answer_id: ans_id.to_i }
      end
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

  def normalize_draft_answers_param(raw_answers, exam_questions_by_id)
    pairs = if raw_answers.is_a?(ActionController::Parameters) || raw_answers.is_a?(Hash)
      raw_answers.to_unsafe_h.map { |eq_id, ans_id| [ eq_id, ans_id ] }
    elsif raw_answers.is_a?(Array)
      raw_answers.map do |entry|
        unless entry.is_a?(ActionController::Parameters) || entry.is_a?(Hash)
          raise InvalidAnswersError, "Formato de respuestas inválido"
        end

        [ entry[:exam_question_id] || entry["exam_question_id"], entry[:answer_id] || entry["answer_id"] ]
      end
    else
      raise InvalidAnswersError, "Formato de respuestas inválido"
    end

    pairs.each_with_object({}) do |(raw_eq_id, raw_answer_id), acc|
      next if raw_answer_id.nil? || raw_answer_id == ""

      eq_id = Integer(raw_eq_id, exception: false)
      answer_id = Integer(raw_answer_id, exception: false)
      eq = eq_id && exam_questions_by_id[eq_id]
      raise InvalidAnswersError, "Pregunta inválida para este examen" unless eq
      raise InvalidAnswersError, "Respuesta inválida para la pregunta" unless answer_id && eq.question.answers.any? { |a| a.id == answer_id }

      acc[eq_id.to_s] = answer_id
    end
  end

  def normalize_flagged_ids_param(raw_flagged, exam_questions_by_id)
    unless raw_flagged.is_a?(Array)
      raise InvalidProgressError, "Formato de preguntas marcadas inválido"
    end

    raw_flagged.map do |raw_id|
      eq_id = Integer(raw_id, exception: false)
      raise InvalidProgressError, "Pregunta marcada inválida para este examen" unless eq_id && exam_questions_by_id.key?(eq_id)

      eq_id
    end.uniq
  end

  def parse_non_negative_integer(value, error_message)
    parsed = Integer(value, exception: false)
    raise InvalidProgressError, error_message unless parsed && parsed >= 0

    parsed
  end
end
