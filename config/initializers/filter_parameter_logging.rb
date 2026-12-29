# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  # Texto libre enviado a los endpoints de IA: puede contener datos clinicos.
  :prompt, :topic,
  # Credencial de proveedor de IA (configuracion en BD / test de conexion).
  :api_key,
  # Credencial de PostHog (feature flags).
  :posthog_api_key,
  # Identificacion del solicitante a especialista.
  :cedula
]
