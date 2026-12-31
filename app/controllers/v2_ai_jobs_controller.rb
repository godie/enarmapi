class V2AiJobsController < ApplicationController
  before_action :authenticate_user!

  # GET /v2/ai/jobs/:id
  # Scoped to Current.user (or any admin for admin-only AI jobs).
  def show
    job = AiJob.find_by(id: params[:id])
    unless job&.accessible_by?(Current.user)
      return render json: { error: "Trabajo de IA no encontrado" }, status: :not_found
    end

    render json: job.as_status_json
  end
end
