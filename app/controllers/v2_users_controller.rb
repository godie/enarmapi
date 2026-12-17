class V2UsersController < ApplicationController
  before_action :authenticate_user!

  # GET /v2/users/:id/public-profile
  def public_profile
    user = User.find(params[:id])
    render json: public_profile_json(user)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Usuario no encontrado" }, status: :not_found
  end

  private

  def public_profile_json(user)
    stats = user.stats
    preferences = user.preferences_hash
    {
      id: user.id,
      nickname: user.username || user.name,
      name: user.name,
      specialty: preferences["specialty"],
      verified: user.achievements.any?,
      avatar: preferences["avatar"],
      stats: {
        totalPoints: user.total_points,
        casesSolved: stats[:questions_answered],
        accuracy: stats[:accuracy_percentage]
      },
      achievements: user.achievements.map { |achievement|
        {
          id: achievement.id,
          name: achievement.name,
          description: achievement.description,
          icon_url: achievement.icon_url,
          points: achievement.points
        }
      }
    }
  end
end
