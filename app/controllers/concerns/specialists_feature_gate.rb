# frozen_string_literal: true

module SpecialistsFeatureGate
  extend ActiveSupport::Concern

  SPECIALIST_NOT_FOUND_RESPONSE = {
    error: "No se encontró el especialista solicitado.",
    error_code: "record_not_found"
  }.freeze

  included do
    before_action :require_specialists_enabled!
  end

  private

  def require_specialists_enabled!
    resolve_current_user!
    return if FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: Current.user)

    render_specialist_not_found
  end

  def render_specialist_not_found
    render json: SPECIALIST_NOT_FOUND_RESPONSE, status: :not_found
  end
end
