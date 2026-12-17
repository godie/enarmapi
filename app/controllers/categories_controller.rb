class CategoriesController < ApplicationController
  before_action :authenticate_admin!, except: [ :index, :show ]
  before_action :set_category, only: %i[ update show destroy ]
  # Modificar especialidades es excepcional: se exige confirmar la contrasena
  # del admin que opera. Ver enarmapi#191.
  before_action :verify_current_password!, only: %i[ create update destroy ]

  # GET /categories
  def index
    @categories = Category.all
    render json: @categories, status: :ok
  end

  # POST /categories
  def create
    @category = Category.new(category_params)
    if @category.save
     render json: @category, status: :created, location: @category
    else
      render json: @category.errors, status: :unprocessable_entity
    end
  end

  # GET /categories/1
  def show
    render json: category_json(@category)
  end

  # PATCH/PUT /categories/1
  def update
     if @category.update(category_params)
      render json: @category, status: :ok, location: @category
     else
      render json: @category.errors, status: :unprocessable_entity
     end
  end

  # DELETE /categories/1
  # Se bloquea con 409 si la categoria tiene contenido asociado: borrarla en
  # cascada arrastraria casos clinicos, preguntas, examenes y flashcards.
  def destroy
    if category_in_use?
      return render json: { error: "La especialidad tiene contenido asociado; no se puede eliminar" }, status: :conflict
    end

    @category.destroy
    head :no_content
  end

  private

  # Exige `current_password` (el password del admin autenticado) para crear,
  # modificar o borrar una especialidad. Sin el -> 401; incorrecto -> 403.
  def verify_current_password!
    password = params[:current_password].presence || params.dig(:category, :current_password)
    return render json: { error: "Se requiere current_password" }, status: :unauthorized if password.blank?

    return if @current_user&.authenticate(password)

    render json: { error: "current_password incorrecta" }, status: :forbidden
  end

  def category_in_use?
    ClinicalCase.exists?(category_id: @category.id) ||
      Question.exists?(category_id: @category.id) ||
      Exam.exists?(category_id: @category.id) ||
      Flashcard.exists?(category_id: @category.id)
  end

  def set_category
    @category = Category.find(params[:id])
  end

  def category_params
      params.require(:category).permit(:name, :description)
  end

  def category_json(category)
    {
      id: category.id,
      name: category.name,
      description: category.description
    }
  end
end
