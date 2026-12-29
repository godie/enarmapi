class UserAnswersController < ApplicationController
  MAX_BATCH_SIZE = 100

  before_action :authenticate_user!

  def create
    raw_answers = raw_user_answers_param

    if raw_answers.size > MAX_BATCH_SIZE
      return render json: {
        errors: [ "No se pueden enviar más de #{MAX_BATCH_SIZE} respuestas por solicitud." ]
      }, status: :unprocessable_content
    end

    submitted_answers = permit_user_answers(raw_answers)

    question_ids = submitted_answers.filter_map { |answer_data| normalize_question_id(answer_data[:question_id]) }
    if question_ids.size != question_ids.uniq.size
      return render json: {
        errors: [ "No se permiten preguntas duplicadas en la misma solicitud." ]
      }, status: :unprocessable_content
    end

    successful_saves = true
    @user_answers_records = []
    @errors = nil

    ActiveRecord::Base.transaction do
      submitted_answers.each do |answer_data|
        user_answer = Current.user.user_answers.build(answer_data)
        if !Current.user.admin? && user_answer.question && !user_answer.question.published_for_practice?
          successful_saves = false
          @errors = [ "La pregunta no está disponible para práctica." ]
          @user_answers_records.clear
          raise ActiveRecord::Rollback
        end

        if user_answer.save
          @user_answers_records << user_answer
        else
          successful_saves = false
          @errors = user_answer.errors.full_messages
          @user_answers_records.clear
          raise ActiveRecord::Rollback
        end
      end
    end

    if successful_saves
      # Optimización para evitar N+1
      @user_answers_records = UserAnswer
        .where(id: @user_answers_records.map(&:id))
        .includes(question: [ :answers, :clinical_case ], answer: {})

      answered_category_ids = @user_answers_records.filter_map do |ua|
        ua.question.effective_category_id
      end.uniq

      # Alias para service si aún existe con nombre viejo
      player_for_service = Current.user
      unlocked_achievements = Achievements::UnlockService.new(
        player_for_service,
        criteria_types: [ "category_accuracy" ],
        category_ids: answered_category_ids
      ).call

      results = @user_answers_records.map do |ua|
        correct_answer = ua.question.answers.find(&:is_correct)
        {
          question_id: ua.question_id,
          answer_id: ua.answer_id,
          is_correct: ua.is_correct,
          explanation: ua.answer.description,
          correct_answer: {
            id: correct_answer&.id,
            text: correct_answer&.text,
            explanation: correct_answer&.description
          }
        }
      end

      response_message = "Respuestas guardadas correctamente!"
      response_message += " ¡Has desbloqueado #{unlocked_achievements.count} nuevos logros!" if unlocked_achievements.any?

      render json: {
        message: response_message,
        results: results,
        unlocked_achievements: unlocked_achievements.map { |ach| { id: ach.id, name: ach.name } }
      }, status: :created
    else
      render json: { errors: @errors || "No se pudieron guardar algunas respuestas." }, status: :unprocessable_content
    end
  end

  def index
    @user_answers = Current.user.user_answers
    render json: @user_answers
  end

  private

  def raw_user_answers_param
    raw_answers = params.require(:user_answers)
    raise ActionController::ParameterMissing, :user_answers unless raw_answers.is_a?(Array)

    raw_answers
  end

  def permit_user_answers(raw_answers)
    raw_answers.map do |answer_param|
      raise ActionController::ParameterMissing, :user_answers unless answer_param.respond_to?(:permit)

      answer_param.permit(:question_id, :answer_id)
    end
  end

  def normalize_question_id(raw_id)
    return nil if raw_id.blank?

    UserAnswer.type_for_attribute(:question_id).cast(raw_id)
  end
end
