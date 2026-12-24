class V2FeaturesController < ApplicationController
  # Sin sesion valida el flag se evalua como OFF; con JWT se usa solo el id
  # numerico del usuario como distinct_id.
  def index
    user = current_user_if_any
    render json: {
      specialistsEnabled: FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: user),
      stripeEnabled: FeatureFlags.enabled?(FeatureFlags::STRIPE, user: user),
      couponsEnabled: FeatureFlags.enabled?(FeatureFlags::COUPONS, user: user)
    }
  end

  private

  def current_user_if_any
    token = decoded_token
    user_id = token[:user_id] || token[:player_id]
    user = User.find_by(id: user_id) if user_id
    user if user && valid_token_version?(token, user)
  end
end
