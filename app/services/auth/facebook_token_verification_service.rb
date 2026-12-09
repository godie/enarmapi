# frozen_string_literal: true

module Auth
  # Service to verify Facebook access tokens received from the frontend.
  # This ensures that the token is valid and was issued by Facebook for our application.
  class FacebookTokenVerificationService
    class TokenVerificationError < StandardError; end

    def initialize
      @app_id = ENV.fetch("FACEBOOK_APP_ID", nil)
      @app_secret = ENV.fetch("FACEBOOK_APP_SECRET", nil)
    end

    # Verifies the Facebook access token and returns user info.
    # @param access_token [String] The Facebook access token from the frontend
    # @return [Hash] User info containing facebook_id, email, name
    # @raises [TokenVerificationError] If the token is invalid or verification fails
    def verify(access_token)
      raise TokenVerificationError, "Access token es requerido" if access_token.blank?
      raise TokenVerificationError, "Configuración de Facebook OAuth incompleta. Contacta al administrador." if @app_id.blank? || @app_secret.blank?

      begin
        # Create OAuth with app credentials
        oauth = Koala::Facebook::OAuth.new(@app_id, @app_secret)

        # Get app access token for debugging
        app_access_token = oauth.get_app_access_token

        # Use Koala to access the Graph API with the app token
        graph = Koala::Facebook::API.new(app_access_token)

        # Debug the user's access token
        debug_token = graph.debug_token(access_token)
        debug_data = debug_token["data"]

        # Check if token is valid
        unless debug_data["is_valid"]
          error_message = debug_data["error_message"] || "Token de Facebook inválido o expirado"
          raise TokenVerificationError, error_message
        end

        # Check if the token is issued for our app
        token_app_id = debug_data["application_id"]
        unless token_app_id == @app_id
          raise TokenVerificationError, "Token no pertenece a esta aplicación"
        end

        # Check that user granted email permission
        scopes = debug_data["scopes"] || []
        unless scopes.include?("email")
          Rails.logger.warn "Facebook token does not have email permission"
        end

        # Get user profile with email using the user's access token
        user_graph = Koala::Facebook::API.new(access_token)
        user_info = user_graph.get_object("me", fields: "id,name,email")

        extract_user_info(user_info)
      rescue TokenVerificationError
        # Keep the specific message raised above; do not let the broad rescue below hide it.
        raise
      rescue Koala::Facebook::AuthenticationError => e
        Rails.logger.warn "Facebook authentication error: #{e.message}"
        raise TokenVerificationError, "Token de Facebook inválido"
      rescue Koala::Facebook::ClientError => e
        Rails.logger.warn "Facebook API error: #{e.message}"
        raise TokenVerificationError, "Error al verificar token de Facebook"
      rescue StandardError => e
        Rails.logger.error "Facebook token verification error: #{e.class} - #{e.message}"
        raise TokenVerificationError, "Error en autenticación con Facebook"
      end
    end

    private

    def extract_user_info(profile)
      {
        facebook_id: profile["id"],
        email: profile["email"].presence || "#{profile['id']}@facebook.local",
        name: profile["name"] || "Usuario Facebook",
        email_verified: profile["email"].present?
      }
    end
  end
end
