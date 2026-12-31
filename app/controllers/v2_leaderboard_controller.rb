class V2LeaderboardController < ApplicationController
  TOP_LIMIT = 100
  LEADERBOARD_SNAPSHOT_CACHE_KEY = "v2_leaderboard/national/snapshot/v3".freeze
  TOP_PLAYERS_CACHE_TTL = 60.seconds
  SNAPSHOT_RACE_CONDITION_TTL = 5.seconds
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

  TOTAL_POINTS_SQL = "(COALESCE(achievement_points.points, 0) + COALESCE(correct_answers.points, 0))".freeze

  TOP_PLAYERS_SELECT = <<~SQL.squish.freeze
    users.id,
    users.username,
    users.name,
    #{TOTAL_POINTS_SQL} AS total_points
  SQL

  TOP_PLAYERS_ORDER = <<~SQL.squish.freeze
    #{TOTAL_POINTS_SQL} DESC,
    users.id ASC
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
    snapshot = Rails.cache.fetch(
      LEADERBOARD_SNAPSHOT_CACHE_KEY,
      expires_in: TOP_PLAYERS_CACHE_TTL,
      race_condition_ttl: SNAPSHOT_RACE_CONDITION_TTL
    ) do
      fetch_leaderboard_snapshot
    end

    current_points = Current.user.total_points.to_i
    current_user_rank = rank_from_snapshot(snapshot, Current.user.id, current_points)

    render json: {
      currentUser: {
        rank: current_user_rank,
        points: current_points,
        avatar: nil,
        nickname: nickname_for(Current.user.username, Current.user.name)
      },
      topPlayers: snapshot[:top_players]
    }
  end

  private

  def fetch_leaderboard_snapshot
    rows = User
      .joins(SCORED_USERS_JOINS)
      .order(Arel.sql(TOP_PLAYERS_ORDER))
      .pluck(Arel.sql("users.id"), Arel.sql(TOTAL_POINTS_SQL))

    user_ids = Array.new(rows.length)
    points = Array.new(rows.length)
    points_by_user_id = {}

    rows.each_with_index do |(id, total_points), index|
      uid = id.to_i
      pts = total_points.to_i
      user_ids[index] = uid
      points[index] = pts
      points_by_user_id[uid] = pts
    end

    top_ids = user_ids.first(TOP_LIMIT)
    identities_by_id = if top_ids.empty?
      {}
    else
      User.where(id: top_ids).pluck(:id, :username, :name).each_with_object({}) do |(id, username, name), map|
        map[id] = [ username, name ]
      end
    end

    top_players = top_ids.each_with_index.map do |id, index|
      username, name = identities_by_id[id]
      {
        id: id,
        rank: index + 1,
        nickname: nickname_for(username, name),
        points: points[index],
        # User no tiene avatar; el front pinta un fallback. Ver enarmapi#158.
        avatar: nil
      }
    end

    {
      user_ids: user_ids,
      points: points,
      points_by_user_id: points_by_user_id,
      top_players: top_players
    }
  end

  def rank_from_snapshot(snapshot, user_id, current_points)
    points = snapshot[:points]
    user_ids = snapshot[:user_ids]
    points_by_user_id = snapshot[:points_by_user_id]

    ahead_count = (0...points.length).bsearch do |index|
      points[index] < current_points || (points[index] == current_points && user_ids[index] >= user_id)
    end || points.length

    snapshot_points = points_by_user_id[user_id]
    ahead_count -= 1 if snapshot_points && snapshot_points > current_points

    ahead_count + 1
  end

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

  def nickname_for(username, name)
    username || name || "DoctorX"
  end
end
