# frozen_string_literal: true

module Auth
  # Service to verify Google ID tokens received from the frontend.
  # This ensures that the token is valid and was issued by Google for our application.
  class GoogleIdTokenVerificationService
    class TokenVerificationError < StandardError; end

    # The gem caches Google's public keys; keep one validator per process so we
    # do not fetch the certs on every login. Thread-safe enough: worst case a
    # couple of instances are built once at boot.
    def self.validator
      @validator ||= GoogleIDToken::Validator.new
    end

    def initialize
      @validator = self.class.validator
    end

    # Verifies the Google ID token and returns the payload with user info.
    #
    # Email-verification contract:
    # - `:email_verified` is `true` only when the verified Google ID token
    #   contains a non-blank `email` AND strictly boolean `email_verified == true`.
    # - Missing, `false`, or non-boolean `email_verified` claims (or a blank
    #   email) always yield `email_verified: false`.
    #
    # @param token [String] The Google ID token from the frontend
    # @param expected_client_id [String] The Google Client ID to validate against
    # @return [Hash] User info containing `:google_id`, `:email`, `:name`, `:email_verified`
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
      email = payload["email"].presence

      {
        google_id: payload["sub"],
        email: email,
        name: payload["name"] || payload["given_name"] || "Usuario",
        email_verified: email.present? && payload["email_verified"] == true
      }
    end
  end
end
