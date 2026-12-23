class QuestionsController < ApplicationController
  before_action :authenticate_admin!
  before_action :set_question, only: [ :show, :update, :destroy ]

  # GET /questions
  # GET /questions?q=:text&category_id=:id&clinical_case_id=:id&page=&per_page=
  def index
    if params[:clinical_case_id]
      @clinical_case = ClinicalCase.find_by(id: params[:clinical_case_id])
      return render json: { error: "No se encontró el caso clínico solicitado.", error_code: "record_not_found" }, status: :not_found unless @clinical_case

      @questions = @clinical_case.questions
    elsif params[:category_id]
      @category = Category.find_by(id: params[:category_id])
      return render json: { error: "No se encontró la especialidad solicitada.", error_code: "record_not_found" }, status: :not_found unless @category

      @questions = Question.by_category(params[:category_id])
    else
      @questions = Question.all
    end

    if params[:q].present?
      @questions = @questions.where("LOWER(questions.text) LIKE ?", "%#{params[:q].to_s.strip.downcase}%")
    end

    @questions = @questions.order(id: :desc).paginate(pagination_params).includes(:answers, :category, :clinical_case)

    render json: {
      current_page: @questions.current_page,
      per_page: @questions.per_page,
      total_entries: @questions.total_entries,
      questions: @questions.map { |q| question_json(q) }
    }
  end

  # GET /questions/:id
  def show
    render json: @question, include: [ :answers, :category, :clinical_case ]
  end

  # POST /questions
  def create
    # ClinicalCase association is now optional, can also be associated directly with a category
    @question = Question.new(question_params)

    if @question.save
      # question_path (relativa) en vez de question_url: la absoluta puede
      # fallar tras guardar (ver clinical_cases_controller#create).
      render json: @question, status: :created, location: question_path(@question),
             include: [ :answers, :category, :clinical_case ]
    else
      render json: @question.errors, status: :unprocessable_content
    end
  end

  # PATCH/PUT /questions/:id
  def update
    if @question.update(question_params)
      render json: @question, include: [ :answers, :category, :clinical_case ]
    else
      render json: @question.errors, status: :unprocessable_content
    end
  end

  # DELETE /questions/:id
  def destroy
    @question.destroy
    head :no_content
  end

  private

  def set_question
    @question = Question.find(params[:id])
  rescue ActiveRecord::RecordNotFound
    render json: { error: "No se encontró la pregunta solicitada.", error_code: "record_not_found" }, status: :not_found
  end

  # Vista de lista: campos de la pregunta + su categoria efectiva (la propia o
  # la del caso clinico) como category_id/category_name. Ver enarmapi#189.
  def question_json(question)
    effective = question.effective_category
    question.as_json(include: [ :answers, :category, :clinical_case ]).merge(
      "category_id" => effective&.id,
      "category_name" => effective&.name
    )
  end

  def question_params
    params.require(:question).permit(
      :text,
      :clinical_case_id, # Added
      :category_id,      # Added
      answers_attributes: [
        :id,
        :_destroy,
        :text,
        :is_correct,
        :description
      ]
    )
  end
end
