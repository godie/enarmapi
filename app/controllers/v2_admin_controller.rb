class V2AdminController < ApplicationController
  before_action :authenticate_admin!

  # GET /v2/admin/stats
  def stats
    start_of_day = Date.today.beginning_of_day

    render json: {
      totalUsers: User.count,
      activeUsersToday: active_users_today(start_of_day),
      newSubscriptions: User.where("created_at >= ?", start_of_day).count,
      revenueToday: 0.0
    }
  end

  private

  # No hay columna de ultimo login; "activo hoy" = respondio algo hoy.
  def active_users_today(start_of_day)
    User.joins(:user_answers)
        .where("user_answers.created_at >= ?", start_of_day)
        .distinct
        .count
  end
end
