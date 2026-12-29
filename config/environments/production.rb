require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Cache assets for far-future expiry since they are all digest stamped.
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # Almacenamiento de archivos: Cloudflare R2 si estan las cuatro variables,
  # si no se cae a :local (disco efimero) para no romper el arranque.
  # Ver docs/storage-r2.md y enarmapi#197. Se carga con require_relative porque
  # el autoloader de Rails aun no esta listo en este punto del arranque.
  require_relative "../storage_service_selection"
  config.active_storage.service = StorageServiceSelection.for_env

  # Aqui Rails.logger aun no existe; el aviso se emite al terminar el arranque.
  config.after_initialize do
    warning = StorageServiceSelection.fallback_warning
    Rails.logger.warn(warning) if warning

    host_warning = HostAllowlist.warning
    Rails.logger.warn(host_warning) if host_warning
  end

  # Assume all access to the app is happening through a SSL-terminating reverse proxy.
  config.assume_ssl = true

  # Force all access to the app over SSL, use Strict-Transport-Security, and use secure cookies.
  config.force_ssl = true

  # Skip http-to-https redirect for the default health check endpoint.
  # config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Log to STDOUT with the current request id as a default log tag.
  config.log_tags = [ :request_id ]
  config.logger   = ActiveSupport::TaggedLogging.logger(STDOUT)

  # Change to "debug" to log everything (including potentially personally-identifiable information!)
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/up"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Supported deployment runs single-process multi-threaded Puma (config/puma.rb).
  # MemoryStore#increment is atomic across threads (unlike FileStore).
  # Switch to a distributed store with atomic increments (Redis/Memcached/Solid Cache)
  # if scaled to multiple Puma workers or instances.
  config.cache_store = :memory_store

  # Durable MySQL-backed Active Job adapter. En Render se habilita el consumo
  # con SOLID_QUEUE_IN_PUMA=1 (plugin ya cargado en config/puma.rb), sin servicio
  # adicional: primero ejecutar db:migrate y verificar con bin/rails ai_queue:verify.
  # Mientras no haya consumidor activo, solo se encolan los trabajos.
  config.active_job.queue_adapter = ENV["SOLID_QUEUE_IN_PUMA"].present? || ENV["RUN_SOLID_QUEUE_WORKER"].present? ?
    :solid_queue : :async

  # Ignore bad email addresses and do not raise email delivery errors.
  # Set this to true and configure the email server for immediate delivery to raise delivery errors.
  # config.action_mailer.raise_delivery_errors = false

  # Set host to be used by links generated in mailer templates.
  config.action_mailer.default_url_options = { host: ENV.fetch("APP_URL", "https://enarm.godieboy.com").sub(%r{https?://}, "").sub(%r{/\z}, "") }

  # SMTP configurable por ENV (GitHub environment "production").
  # Si no hay SMTP configurado, el envio falla con un error claro en vez de
  # fingir que se mando el correo.
  if ENV["SMTP_ADDRESS"].present?
    config.action_mailer.delivery_method = :smtp
    config.action_mailer.smtp_settings = {
      address: ENV["SMTP_ADDRESS"],
      port: ENV.fetch("SMTP_PORT", 587).to_i,
      user_name: ENV["SMTP_USERNAME"],
      password: ENV["SMTP_PASSWORD"],
      authentication: ENV.fetch("SMTP_AUTHENTICATION", "plain"),
      enable_starttls_auto: ENV.fetch("SMTP_ENABLE_STARTTLS", "true") == "true"
    }
    config.action_mailer.raise_delivery_errors = true
  end

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # Enable DNS rebinding protection and other `Host` header attacks.
  # Se carga con require_relative porque el autoloader de Rails aun no esta listo.
  require_relative "../host_allowlist"
  config.hosts = HostAllowlist.for_env

  # Skip DNS rebinding protection for the default health check endpoint.
  config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
end
