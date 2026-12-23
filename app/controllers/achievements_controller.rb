# frozen_string_literal: true

class AchievementsController < ApplicationController
  before_action :authenticate_admin!, only: [ :create, :update, :destroy, :upload_icon ]
  before_action :set_achievement, only: [ :update, :destroy, :upload_icon ]

  # GET /achievements
  def index
    @achievements = Achievement.with_attached_icon.all
    render json: @achievements.map { |a| achievement_json(a) }
  end

  # POST /achievements (solo admin)
  def create
    @achievement = Achievement.new(achievement_params)
    if @achievement.save
      render json: achievement_json(@achievement), status: :created
    else
      render json: { errors: @achievement.errors.full_messages }, status: :unprocessable_content
    end
  end

  # PATCH/PUT /achievements/:id (solo admin)
  def update
    if @achievement.update(achievement_params)
      render json: achievement_json(@achievement)
    else
      render json: { errors: @achievement.errors.full_messages }, status: :unprocessable_content
    end
  end

  # POST /achievements/:id/icon (solo admin, multipart)
  def upload_icon
    file = params[:icon]
    return render json: { error: "Imagen requerida" }, status: :bad_request if file.blank?

    result = UploadedFileValidator.call(
      file,
      allowed_types: Achievement::ALLOWED_ICON_TYPES,
      max_size: Achievement::MAX_ICON_SIZE,
      invalid_type_message: "Icon debe ser PNG o JPG",
      max_size_message: "Icon no debe superar 1 MB"
    )
    if result.errors.any?
      return render json: { errors: result.errors }, status: :unprocessable_content
    end

    # No se persiste el Content-Type declarado por el cliente: se adjunta el
    # tipo detectado por Marcel sobre los bytes reales. Ver enarmapi#193.
    @achievement.icon.attach(
      io: result.io,
      filename: File.basename(file.original_filename.to_s).gsub(/[^A-Za-z0-9._-]/, "_"),
      content_type: result.content_type
    )
    if @achievement.save
      render json: achievement_json(@achievement)
    else
      render json: { errors: @achievement.errors.full_messages }, status: :unprocessable_content
    end
  end

  # DELETE /achievements/:id (solo admin)
  def destroy
    @achievement.destroy
    head :no_content
  end

  private

  def set_achievement
    @achievement = Achievement.find(params[:id])
  end

  def achievement_params
    params.require(:achievement).permit(:name, :description, :icon_url, :points, criteria: {})
  end

  def achievement_json(achievement)
    achievement.as_json(except: [ :created_at, :updated_at ]).merge(
      "icon_url" => icon_url(achievement)
    )
  end

  # URL prefirmada del attachment (R2/Active Storage), nunca el valor crudo.
  def icon_url(achievement)
    return achievement.icon_url unless achievement.icon.attached?

    api_blob_url(achievement.icon)
  end
end
