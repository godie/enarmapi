class V2FeaturesController < ApplicationController
  # Sin sesion valida el flag se evalua como OFF; con JWT se usa solo el id
  # numerico del usuario como distinct_id.
  def index
    user = user_from_token
    render json: {
      specialistsEnabled: FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: user),
      stripeEnabled: FeatureFlags.enabled?(FeatureFlags::STRIPE, user: user),
      couponsEnabled: FeatureFlags.enabled?(FeatureFlags::COUPONS, user: user)
    }
  end
end
