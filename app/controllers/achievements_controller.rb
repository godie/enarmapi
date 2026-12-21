# frozen_string_literal: true

class AchievementsController < ApplicationController
  before_action :authenticate_admin!, only: [ :create, :update, :destroy, :upload_icon ]
  before_action :set_achievement, only: [ :update, :destroy, :upload_icon ]

  # GET /achievements
  def index
    @achievements = Achievement.all
    render json: @achievements.map { |a| achievement_json(a) }
  end

  # POST /achievements (solo admin)
  def create
    @achievement = Achievement.new(achievement_params)
    if @achievement.save
      render json: achievement_json(@achievement), status: :created
    else
      render json: { errors: @achievement.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # PATCH/PUT /achievements/:id (solo admin)
  def update
    if @achievement.update(achievement_params)
      render json: achievement_json(@achievement)
    else
      render json: { errors: @achievement.errors.full_messages }, status: :unprocessable_entity
    end
  end

  # POST /achievements/:id/icon (solo admin, multipart)
  def upload_icon
    file = params[:icon]
    return render json: { error: "Imagen requerida" }, status: :bad_request if file.blank?

    errors = validate_icon(file)
    if errors.any?
      return render json: { errors: errors }, status: :unprocessable_entity
    end

    @achievement.icon.attach(file)
    if @achievement.save
      render json: achievement_json(@achievement)
    else
      render json: { errors: @achievement.errors.full_messages }, status: :unprocessable_entity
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

    rails_blob_url(achievement.icon, host: request.base_url)
  rescue StandardError
    nil
  end

  def validate_icon(file)
    unless file.respond_to?(:tempfile) || file.respond_to?(:to_io)
      return [ "Icon debe ser PNG o JPG" ]
    end

    io = file.respond_to?(:tempfile) ? file.tempfile : file.to_io
    io.rewind if io.respond_to?(:rewind)
    detected = Marcel::MimeType.for(io)
    io.rewind if io.respond_to?(:rewind)

    errors = []
    errors << "Icon debe ser PNG o JPG" unless Achievement::ALLOWED_ICON_TYPES.include?(detected)
    size = file.respond_to?(:size) ? file.size : io.size
    errors << "Icon no debe superar 1 MB" if size > Achievement::MAX_ICON_SIZE
    errors
  end
end
