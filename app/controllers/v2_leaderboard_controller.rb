class V2LeaderboardController < ApplicationController
  TOP_LIMIT = 100
  TOP_PLAYERS_CACHE_KEY = "v2_leaderboard/national/top_100/v2".freeze
  TOP_PLAYERS_CACHE_TTL = 60.seconds
  RATE_LIMIT_REQUESTS = 30
  RATE_LIMIT_WINDOW = 1.minute

  SCORED_USERS_JOINS = <<~SQL.squish.freeze
    LEFT JOIN (
      SELECT user_achievements.user_id, COALESCE(SUM(achievements.points), 0) AS points
      FROM user_achievements
      INNER JOIN achievements ON achievements.id = user_achievements.achievement_id
      GROUP BY user_achievements.user_id
    ) AS achievement_points ON achievement_points.user_id = users.id
    LEFT JOIN (
      SELECT user_answers.user_id, COUNT(DISTINCT user_answers.question_id) AS points
      FROM user_answers
      WHERE user_answers.is_correct = TRUE
      GROUP BY user_answers.user_id
    ) AS correct_answers ON correct_answers.user_id = users.id
  SQL

  TOP_PLAYERS_SELECT = <<~SQL.squish.freeze
    users.id,
    users.username,
    users.name,
    (COALESCE(achievement_points.points, 0) + COALESCE(correct_answers.points, 0)) AS total_points
  SQL

  TOP_PLAYERS_ORDER = <<~SQL.squish.freeze
    (COALESCE(achievement_points.points, 0) + COALESCE(correct_answers.points, 0)) DESC,
    users.id ASC
  SQL

  RANK_AHEAD_CONDITION = <<~SQL.squish.freeze
    (COALESCE(achievement_points.points, 0) + COALESCE(correct_answers.points, 0)) > :points
    OR (
      (COALESCE(achievement_points.points, 0) + COALESCE(correct_answers.points, 0)) = :points
      AND users.id < :user_id
    )
  SQL

  before_action :authenticate_user!

  rate_limit to: RATE_LIMIT_REQUESTS,
    within: RATE_LIMIT_WINDOW,
    only: :national,
    name: "v2_leaderboard_national",
    store: RATE_LIMIT_STORE_PROXY,
    by: -> { Current.user&.id || request.remote_ip },
    with: RATE_LIMIT_RESPONSE

  def national
    top_players = Rails.cache.fetch(TOP_PLAYERS_CACHE_KEY, expires_in: TOP_PLAYERS_CACHE_TTL) do
      fetch_top_players
    end

    current_points = Current.user.total_points.to_i
    current_user_rank = fetch_user_rank(Current.user.id, current_points)

    render json: {
      currentUser: {
        rank: current_user_rank,
        points: current_points,
        avatar: nil,
        nickname: nickname_for(Current.user.username, Current.user.name)
      },
      topPlayers: top_players
    }
  end

  private

  def fetch_top_players
    User
      .joins(SCORED_USERS_JOINS)
      .select(TOP_PLAYERS_SELECT)
      .order(Arel.sql(TOP_PLAYERS_ORDER))
      .limit(TOP_LIMIT)
      .each_with_index
      .map do |user, index|
        {
          id: user.id,
          rank: index + 1,
          nickname: nickname_for(user.username, user.name),
          # Se lee el alias ya calculado por SQL: User#total_points dispararia
          # dos queries adicionales por fila (N+1). Ver enarmapi#286.
          points: user.read_attribute("total_points").to_i,
          # User no tiene avatar; el front pinta un fallback. Ver enarmapi#158.
          avatar: nil
        }
      end
  end

  def fetch_user_rank(user_id, points)
    User
      .joins(SCORED_USERS_JOINS)
      .where(RANK_AHEAD_CONDITION, points: points, user_id: user_id)
      .count + 1
  end

  def nickname_for(username, name)
    username || name || "DoctorX"
  end
end
