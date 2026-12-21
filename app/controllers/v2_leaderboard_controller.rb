class V2LeaderboardController < ApplicationController
  before_action :authenticate_user!

  def national
    # total_points does two aggregates per user; load them in bulk to avoid 2N+1 queries.
    achievement_points = UserAchievement.joins(:achievement).group(:user_id).sum("achievements.points")
    correct_answers = UserAnswer.correct.group(:user_id).distinct.count(:question_id)

    scored = User.all.map { |user|
      [ user, achievement_points[user.id].to_i + correct_answers[user.id].to_i ]
    }.sort_by { |_user, points| -points }

    top_players = scored.take(100).each_with_index.map do |(user, points), index|
      {
        rank: index + 1,
        nickname: user.username || user.name || "DoctorX",
        points: points,
        # User no tiene avatar; el front pinta un fallback. Ver enarmapi#158.
        avatar: nil
      }
    end

    current_points = achievement_points[Current.user.id].to_i + correct_answers[Current.user.id].to_i
    current_user_rank = scored.index { |user, _points| user.id == Current.user.id } + 1

    render json: {
      currentUser: {
        rank: current_user_rank,
        points: current_points,
        avatar: nil,
        nickname: Current.user.username || Current.user.name || "DoctorX"
      },
      topPlayers: top_players
    }
  end
end
