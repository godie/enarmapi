# frozen_string_literal: true

require "uri"

# Seleccion del servicio de Active Storage en produccion.
# Cloudflare R2 solo se usa si estan las cuatro variables y el endpoint es una
# URL https de cuenta (sin credenciales, params ni fragmentos); si no, se cae a
# :local (disco efimero) para no romper el arranque. Ver enarmapi#197.
#
# Se carga con require_relative desde config/environments/production.rb porque
# ese archivo corre antes de que el autoloader de Rails este disponible.
module StorageServiceSelection
  R2_VARIABLES = %w[R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_BUCKET R2_ENDPOINT].freeze

  # Normaliza UNA sola vez: quita espacios a las cuatro variables. El valor
  # devuelto es el que debe llegar al SDK (storage.yml lo usa para el endpoint).
  def self.normalized_env(env = ENV)
    R2_VARIABLES.to_h { |key| [ key, env[key].to_s.strip ] }
  end

  def self.missing(env = ENV)
    normalized_env(env).select { |_key, value| value.empty? }.keys
  end

  # Con las cuatro variables presentes, el endpoint debe ser una URL https
  # de cuenta: sin usuario/.password, sin query ni fragmento.
  def self.invalid_endpoint?(env = ENV)
    return false unless missing(env).empty?

    uri = URI.parse(normalized_env(env)["R2_ENDPOINT"])
    uri.scheme != "https" || uri.host.to_s.empty? ||
      uri.userinfo || uri.query || uri.fragment
  rescue URI::InvalidURIError
    true
  end
  def self.for_env(env = ENV)
    missing(env).empty? && !invalid_endpoint?(env) ? :cloudflare : :local
  end

  # Aviso para el log cuando se cae a :local. Se llama en after_initialize,
  # cuando Rails.logger ya existe (durante la carga del environment aun no).
  # Nunca incluye valores: solo nombres de variable o el motivo generico.
  def self.fallback_warning(env = ENV)
    if (absent = missing(env)).any?
      "R2 no configurado (faltan: #{absent.join(', ')}); " \
        "Active Storage usa :local (disco efimero, los archivos se pierden en cada deploy)."
    elsif invalid_endpoint?(env)
      "R2 no configurado (R2_ENDPOINT debe ser una URL https de cuenta valida); " \
        "Active Storage usa :local (disco efimero, los archivos se pierden en cada deploy)."
    end
  end
end
