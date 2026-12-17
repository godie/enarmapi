require "test_helper"
require "open3"
require "openssl"
require "uri"
require "active_storage/service/s3_service"
require Rails.root.join("config/storage_service_selection")

# La seleccion de servicio de Active Storage en produccion depende de las
# variables de R2. Ver enarmapi#197.
class StorageServiceSelectionTest < ActiveSupport::TestCase
  R2_VARS = %w[R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_BUCKET R2_ENDPOINT].freeze

  FULL_ENV = {
    "R2_ACCESS_KEY_ID" => "key",
    "R2_SECRET_ACCESS_KEY" => "secret",
    "R2_BUCKET" => "bucket",
    "R2_ENDPOINT" => "https://account.r2.cloudflarestorage.com"
  }.freeze

  test "uses cloudflare when all four R2 variables are present" do
    assert_equal :cloudflare, StorageServiceSelection.for_env(FULL_ENV)
  end
  test "falls back to local when a variable is missing" do
    R2_VARS.each do |missing|
      assert_equal :local, StorageServiceSelection.for_env(FULL_ENV.except(missing)),
                   "sin #{missing} debe caer a :local"
    end
  end
  test "blank variables count as missing" do
    env = R2_VARS.to_h { |key| [ key, "" ] }
    assert_equal :local, StorageServiceSelection.for_env(env)
  end
  test "the fallback warning names only variables, never values" do
    env = FULL_ENV.merge("R2_SECRET_ACCESS_KEY" => "") # valor sensible ausente
    message = StorageServiceSelection.fallback_warning(env)
    assert_includes message, "R2_SECRET_ACCESS_KEY"
    assert_includes message, "R2 no configurado"
    refute_includes message, "secret" # nunca el valor de otra variable
    assert_nil StorageServiceSelection.fallback_warning(FULL_ENV),
               "con R2 configurado no debe haber aviso"
  end
  test "rejects non-https, credentials, params and fragments in the endpoint" do
    [
      "http://account.r2.cloudflarestorage.com", "ftp://x", "not-a-url",
      "https://user:pass@account.r2.cloudflarestorage.com",
      "https://account.r2.cloudflarestorage.com?x=1",
      "https://account.r2.cloudflarestorage.com#f"
    ].each do |endpoint|
      env = FULL_ENV.merge("R2_ENDPOINT" => endpoint)
      assert_equal :local, StorageServiceSelection.for_env(env),
                   "endpoint #{endpoint} no debe seleccionar R2"
      assert_includes StorageServiceSelection.fallback_warning(env), "R2_ENDPOINT"
      refute_includes StorageServiceSelection.fallback_warning(env), endpoint
    end
  end
  test "accepts a valid https endpoint and normalizes whitespace" do
    env = FULL_ENV.merge("R2_ENDPOINT" => " https://x.r2.cloudflarestorage.com ")
    assert_equal :cloudflare, StorageServiceSelection.for_env(env)
    assert_equal "https://x.r2.cloudflarestorage.com",
                 StorageServiceSelection.normalized_env(env)["R2_ENDPOINT"]
    assert_nil StorageServiceSelection.fallback_warning(env)
  end

  # ---- arranque real de produccion (entorno allowlist, sin heredar nada) ----

  # unsetenv_others: no hereda R2_*, DATABASE_URL ni perfiles AWS del padre.
  # En CI database.yml solo define "test" (no "production"): el hijo necesita
  # un DATABASE_URL explicito, construido desde la conexion de test actual.
  def test_database_url
    c = ActiveRecord::Base.connection_db_config.configuration_hash
    credentials = [ c[:username], c[:password] ].map { |v| URI.encode_www_form_component(v.to_s) }.join(":")
    "mysql2://#{credentials}@#{c[:host]}:#{c[:port]}/#{c[:database]}"
  end
  def boot_env(extra = {}, parent_r2: false)
    allowlist = {
      "PATH" => ENV["PATH"],
      "GEM_HOME" => ENV["GEM_HOME"], "GEM_PATH" => ENV["GEM_PATH"],
      "RBENV_VERSION" => ENV["RBENV_VERSION"], "HOME" => ENV["HOME"],
      "RAILS_ENV" => "production",
      "SECRET_KEY_BASE" => "a" * 64,
      "DATABASE_URL" => test_database_url,
      "AWS_CONFIG_FILE" => "/dev/null", "AWS_SHARED_CREDENTIALS_FILE" => "/dev/null"
    }
    # Con parent_r2 se simula que el padre tiene R2 reales: no deben filtrarse.
    allowlist.merge!(FULL_ENV.transform_values { |v| "PARENT-#{v}" }) if parent_r2
    # Un valor nil elimina la clave: simula que el padre la tiene pero aca falta.
    allowlist.merge(extra).compact
  end
  def boot(env)
    output, status = Open3.capture2e(
      env, "bin/rails", "runner",
      'puts "SERVICE=#{ActiveStorage::Blob.service.name}"',
      { unsetenv_others: true, chdir: Rails.root.to_s }
    )
    # Nunca exponer el DATABASE_URL (credenciales) en el mensaje de fallo.
    safe_output = output.gsub(env["DATABASE_URL"].to_s, "[DATABASE_URL]")
    assert status.success?, "el arranque en produccion fallo:\n#{safe_output}"
    output
  end
  private :boot_env, :boot

  test "production boots with cloudflare when R2 is configured" do
    assert_includes boot(boot_env(FULL_ENV, parent_r2: true)), "SERVICE=cloudflare"
  end
  test "production boots with local and warns when R2 is not configured" do
    output = boot(boot_env({ "RAILS_LOG_TO_STDOUT" => "1" }, parent_r2: true))
    assert_includes output, "SERVICE=local"
    assert_includes output, "R2 no configurado"
    refute_includes output, "PARENT-"
  end
  test "production boots with local and warns on partial R2 config, naming no values" do
    partial = FULL_ENV.merge("R2_BUCKET" => nil, "RAILS_LOG_TO_STDOUT" => "1")
    output = boot(boot_env(partial, parent_r2: true))
    assert_includes output, "SERVICE=local"
    assert_includes output, "R2_BUCKET"
    refute_includes output, "account.r2.cloudflarestorage.com" # nunca valores
  end
  test "production boot normalizes surrounding whitespace in R2 values" do
    env = FULL_ENV.transform_values { |v| " #{v} " }
    output = boot(boot_env(env, parent_r2: true))
    assert_includes output, "SERVICE=cloudflare"
  end

  # ---- storage.yml ----
  test "cloudflare service has the R2-compatible checksum settings" do
    cloudflare = storage_config["cloudflare"]

    assert_equal "S3", cloudflare["service"]
    assert_equal "auto", cloudflare["region"]
    assert_equal true, cloudflare["force_path_style"]
    assert_equal "when_required", cloudflare["request_checksum_calculation"]
    assert_equal "when_required", cloudflare["response_checksum_validation"]
  end
  test "ENV values are serialized as strings so YAML cannot reinterpret them" do
    tricky = {
      "R2_ACCESS_KEY_ID" => "true",
      "R2_SECRET_ACCESS_KEY" => "a: b",
      "R2_BUCKET" => "null",
      "R2_ENDPOINT" => "https://account.r2.cloudflarestorage.com"
    }
    with_env(tricky) do
      cloudflare = storage_config["cloudflare"]
      assert_equal "true", cloudflare["access_key_id"]
      assert_equal "a: b", cloudflare["secret_access_key"]
      assert_equal "null", cloudflare["bucket"]
    end
  end
  test "local and test services remain available" do
    config = storage_config
    assert_equal "Disk", config["local"]["service"]
    assert_equal "Disk", config["test"]["service"]
  end

  # ---- transport: el PUT de una imagen no debe llevar doble checksum ----
  test "R2 PUT keeps the exact Base64 Content-MD5 and sends no extra SDK checksum" do
    with_env(FULL_ENV.merge("AWS_CONFIG_FILE" => "/dev/null",
                           "AWS_SHARED_CREDENTIALS_FILE" => "/dev/null")) do
      config = storage_config["cloudflare"].symbolize_keys.except(:service)
      service = ActiveStorage::Service::S3Service.new(**config)

      stub_request(:put, %r{account\.r2\.cloudflarestorage\.com})
        .with { |request| @put_headers = request.headers; true }
        .to_return(status: 200)

      body = "contenido"
      checksum = OpenSSL::Digest::MD5.base64digest(body)
      service.upload("key", StringIO.new(body), checksum: checksum)

      headers = @put_headers.transform_keys { |k| k.to_s.downcase }
      assert_equal checksum, headers["content-md5"], "Content-MD5 debe ser el Base64 exacto"
      refute headers.key?("x-amz-checksum-crc32"), "el SDK no debe agregar CRC32"
      refute headers.key?("x-amz-sdk-checksum-algorithm"), "el SDK no debe agregar el algoritmo"
    end
  end

  private

  # Guarda y restaura TODAS las claves modificadas (incluidos los paths AWS).
  def with_env(env)
    old = env.keys.to_h { |key| [ key, ENV[key] ] }
    env.each { |key, value| ENV[key] = value }
    yield
  ensure
    old.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end
  # config/storage.yml completo (con los valores de ENV resueltos).
  def storage_config
    YAML.safe_load(
      ERB.new(Rails.root.join("config/storage.yml").read).result,
      aliases: true
    )
  end
end
