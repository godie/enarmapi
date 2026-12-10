# frozen_string_literal: true

module Auth
  # Service to verify Google ID tokens received from the frontend.
  # This ensures that the token is valid and was issued by Google for our application.
  class GoogleIdTokenVerificationService
    class TokenVerificationError < StandardError; end

    def initialize
      @validator = GoogleIDToken::Validator.new(expiry: 300)
    end

    # Verifies the Google ID token and returns the payload with user info.
    # @param token [String] The Google ID token from the frontend
    # @param expected_client_id [String] The Google Client ID to validate against
    # @return [Hash] The verified token payload containing email, name, sub (google_id)
    # @raises [TokenVerificationError] If the token is invalid or verification fails
    def verify(token, expected_client_id: client_id)
      raise TokenVerificationError, "Token es requerido" if token.blank?
      raise TokenVerificationError, "Configuración de Google OAuth incompleta. Contacta al administrador." if expected_client_id.blank?

      # The gem raises (never returns nil), so rescue its errors by name instead.
      payload = @validator.check(token, expected_client_id)
      extract_user_info(payload)
    rescue GoogleIDToken::ValidationError, GoogleIDToken::CertificateError => e
      raise TokenVerificationError, e.message
    end

    private

    def client_id
      ENV.fetch("GOOGLE_CLIENT_ID", nil)
    end

    def extract_user_info(payload)
      {
        google_id: payload["sub"],
        email: payload["email"],
        name: payload["name"] || payload["given_name"] || "Usuario",
        email_verified: payload["email_verified"] == true
      }
    end
  end
end
