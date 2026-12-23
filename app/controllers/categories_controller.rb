class CategoriesController < ApplicationController
  before_action :authenticate_admin!, except: [ :index, :show ]
  # Modificar especialidades es excepcional: se exige confirmar la contrasena
  # del admin que opera. Ver enarmapi#191.
  # Va ANTES de set_category para que un id inexistente en update/destroy
  # responda 401/403 (falta la contrasena) y no 404.
  before_action :verify_current_password!, only: %i[ create update destroy ]
  before_action :set_category, only: %i[ update show destroy ]

  # GET /categories
  def index
    @categories = Category.all
    render json: @categories, status: :ok
  end

  # POST /categories
  def create
    @category = Category.new(category_params)
    if @category.save
     # category_path (relativa) en vez del modelo: la absoluta puede fallar tras
     # guardar (ver clinical_cases_controller#create).
     render json: @category, status: :created, location: category_path(@category)
    else
      render json: @category.errors, status: :unprocessable_content
    end
  end

  # GET /categories/1
  def show
    render json: category_json(@category)
  end

  # PATCH/PUT /categories/1
  def update
     if @category.update(category_params)
      render json: @category, status: :ok, location: category_path(@category)
     else
      render json: @category.errors, status: :unprocessable_content
     end
  end

  # DELETE /categories/1
  # Se bloquea con 409 si la categoria tiene contenido asociado: borrarla en
  # cascada arrastraria casos clinicos, preguntas, examenes y flashcards.
  def destroy
    if category_in_use?
      return render json: { error: "La especialidad tiene contenido asociado; no se puede eliminar", error_code: "category_in_use" }, status: :conflict
    end

    @category.destroy
    head :no_content
  end

  private

  # Exige `current_password` (el password del admin autenticado) para crear,
  # modificar o borrar una especialidad. Sin el -> 401; incorrecto -> 403.
  # Solo se acepta una cadena: un hash/array (p.ej. current_password[x]=y)
  # seria un 500 al llegar a authenticate.
  def verify_current_password!
    password = current_password_param
    if password.blank?
      return render json: { error: "Debes confirmar tu contraseña actual.", error_code: "current_password_required" }, status: :unauthorized
    end

    # Solo se acepta una cadena: un hash/array (p.ej. current_password[x]=y)
    # seria un 500 al llegar a authenticate.
    unless password.is_a?(String)
      return render json: { error: "La contraseña actual no tiene un formato válido.", error_code: "current_password_invalid" }, status: :bad_request
    end

    return if @current_user&.authenticate(password)

    render json: { error: "La contraseña actual es incorrecta.", error_code: "current_password_incorrect" }, status: :forbidden
  end

  # Acepta la contrasena en el body top-level o dentro de `category`. Se lee
  # con calma porque `params[:category]` puede no ser un hash (string, etc.).
  def current_password_param
    top_level = params[:current_password]
    return top_level if top_level.present?

    category = params[:category]
    category[:current_password] if category.is_a?(ActionController::Parameters) || category.is_a?(Hash)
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
