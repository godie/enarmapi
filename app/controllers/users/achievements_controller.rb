# frozen_string_literal: true

module Users
  class AchievementsController < ApplicationController
    before_action :authenticate_user!
    before_action :set_user
    before_action :authorize_user!

    # GET /users/:user_id/achievements
    def index
      user_achievements = @user.user_achievements.includes(achievement: { icon_attachment: :blob })

      payload = user_achievements.map do |user_achievement|
        achievement = user_achievement.achievement
        json = achievement.as_json(except: [ :created_at, :updated_at, :criteria ])
        json["icon_url"] = begin
          if achievement.icon.attached?
            rails_blob_url(achievement.icon, host: request.base_url)
          else
            achievement.icon_url
          end
        rescue StandardError
          nil
        end
        json.merge(user_achievement.as_json(only: [ :achieved_at, :progress ]))
      end

      render json: payload
    end

    private

    def set_user
      # Support both user_id (from /users/:user_id/achievements) and player_id (from /players/:player_id/achievements)
      user_id = params[:user_id] || params[:player_id]
      raise ActiveRecord::RecordNotFound unless user_id.to_s.match?(/\A\d+\z/)

      @user = User.find(user_id)
    rescue ActiveRecord::RecordNotFound
      render json: { error: "Usuario no encontrado" }, status: :not_found
    end

    def authorize_user!
      return if Current.user.admin? || @user.id == Current.user.id

      render json: { error: "No autorizado" }, status: :forbidden
    end
  end
end
