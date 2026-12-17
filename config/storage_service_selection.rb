# frozen_string_literal: true

# Seleccion del servicio de Active Storage en produccion.
# Cloudflare R2 solo se usa si estan las cuatro variables; si falta alguna se
# cae a :local (disco efimero) para no romper el arranque. Ver enarmapi#197.
#
# Se carga con require_relative desde config/environments/production.rb porque
# ese archivo corre antes de que el autoloader de Rails este disponible.
module StorageServiceSelection
  R2_VARIABLES = %w[R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_BUCKET R2_ENDPOINT].freeze

  def self.missing(env = ENV)
    R2_VARIABLES.select { |key| env[key].to_s.strip.empty? }
  end

  def self.for_env(env = ENV)
    missing(env).empty? ? :cloudflare : :local
  end

  # Aviso para el log cuando se cae a :local. Se llama en after_initialize,
  # cuando Rails.logger ya existe (durante la carga del environment aun no).
  def self.fallback_warning(env = ENV)
    return if missing(env).empty?

    "R2 no configurado (faltan: #{missing(env).join(', ')}); " \
      "Active Storage usa :local (disco efimero, los archivos se pierden en cada deploy)."
  end
end
