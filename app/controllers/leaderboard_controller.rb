class LeaderboardController < ApplicationController
  before_action :authenticate_user!

  # GET /leaderboard
  def index
    # Rank users by total achievement points
    top_users = User.joins(:achievements)
                    .group(:id)
                    .select("users.id, users.name, users.username, SUM(achievements.points) AS total_points")
                    .order("total_points DESC")
                    .limit(10)

    render json: top_users.map { |user|
      {
        username: user.username.presence || user.name.presence || "DoctorX",
        total_points: user.total_points.to_i
      }
    }
  end
end
