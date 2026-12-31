class V2UsersController < ApplicationController
  SEARCH_LIMIT = 10
  MIN_SEARCH_LENGTH = 2
  SEARCH_RATE_LIMIT_USER = 30
  SEARCH_RATE_LIMIT_IP = 60

  before_action :authenticate_user!
  # Limite por usuario autenticado y tope por IP (store compartido via proxy).
  rate_limit to: SEARCH_RATE_LIMIT_USER, within: 1.minute, only: :search,
    name: "v2_users_search_user", store: RATE_LIMIT_STORE_PROXY,
    by: -> { Current.user&.id }, with: RATE_LIMIT_RESPONSE
  rate_limit to: SEARCH_RATE_LIMIT_IP, within: 1.minute, only: :search,
    name: "v2_users_search_ip", store: RATE_LIMIT_STORE_PROXY,
    by: -> { request.remote_ip }, with: RATE_LIMIT_RESPONSE

  # GET /v2/users/search?q=...
  def search
    raw_query = params[:q].is_a?(String) ? params[:q].strip : ""
    if raw_query.length < MIN_SEARCH_LENGTH
      render json: []
      return
    end

    normalized = raw_query.downcase
    pattern = "%#{ActiveRecord::Base.sanitize_sql_like(normalized)}%"

    users = User.where.not(id: Current.user.id)
                .where("LOWER(name) LIKE :pattern OR LOWER(username) LIKE :pattern", pattern: pattern)
                .order(:name, :id)
                .limit(SEARCH_LIMIT)
                .to_a

    specialties_by_user_id = User.specialty_names_for(users)
    render json: users.map { |user| search_result_json(user, specialty: specialties_by_user_id[user.id]) }
  end

  # GET /v2/users/:id/public-profile
  def public_profile
    user = User.find(params[:id])
    render json: public_profile_json(user)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Usuario no encontrado" }, status: :not_found
  end

  private

  def search_result_json(user, specialty:)
    preferences = user.preferences_hash
    {
      id: user.id,
      name: user.name,
      username: user.username,
      specialty: specialty,
      avatar: preferences["avatar"]
    }
  end

  def public_profile_json(user)
    stats = user.stats(include_progress_by_specialty: false)
    preferences = user.preferences_hash
    specialist_verified = FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: Current.user) &&
                          user.specialist_profile&.is_verified? == true
    json = {
      id: user.id,
      nickname: user.username || user.name,
      name: user.name,
      specialty: user.display_specialty,
      verified: specialist_verified,
      avatar: preferences["avatar"],
      stats: {
        totalPoints: user.total_points,
        casesSolved: stats[:cases_solved],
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
    json["specialistVerified"] = true if specialist_verified
    json
  end
end
