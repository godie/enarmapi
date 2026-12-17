require "test_helper"
require "open3"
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
  test "the fallback warning names the missing variables" do
    message = StorageServiceSelection.fallback_warning({})
    assert_includes message, "R2 no configurado"
    assert_includes message, "R2_ACCESS_KEY_ID"
    assert_nil StorageServiceSelection.fallback_warning(FULL_ENV),
             "con R2 configurado no debe haber aviso"
  end
  test "production boots with the cloudflare service when R2 is configured" do
    env = {
      "RAILS_ENV" => "production",
      "SECRET_KEY_BASE" => "a" * 64,
      "DATABASE_HOST" => "127.0.0.1", "DATABASE_PORT" => "13307",
      "DATABASE_USER" => "root", "DATABASE_PASSWORD" => "password",
      # No depender de la config AWS del entorno (perfiles SSO vencidos).
      "AWS_CONFIG_FILE" => "/dev/null", "AWS_SHARED_CREDENTIALS_FILE" => "/dev/null"
    }.merge(FULL_ENV)
    output, status = Open3.capture2e(
      env, "bin/rails", "runner",
      'puts "SERVICE=#{ActiveStorage::Blob.service.name}"', chdir: Rails.root.to_s
    )
    assert status.success?, "el arranque con R2 fallo:\n#{output}"
    assert_includes output, "SERVICE=cloudflare"
  end
  test "production boots with local and logs a warning when R2 is not configured" do
    env = {
      "RAILS_ENV" => "production",
      "SECRET_KEY_BASE" => "a" * 64,
      "RAILS_LOG_TO_STDOUT" => "1",
      "DATABASE_HOST" => "127.0.0.1", "DATABASE_PORT" => "13307",
      "DATABASE_USER" => "root", "DATABASE_PASSWORD" => "password",
      "AWS_CONFIG_FILE" => "/dev/null", "AWS_SHARED_CREDENTIALS_FILE" => "/dev/null"
    }
    output, status = Open3.capture2e(
      env, "bin/rails", "runner",
      'puts "SERVICE=#{ActiveStorage::Blob.service.name}"', chdir: Rails.root.to_s
    )
    assert status.success?, "el arranque sin R2 fallo:\n#{output}"
    assert_includes output, "SERVICE=local"
    assert_includes output, "R2 no configurado"
  end
  test "the cloudflare service is defined in storage.yml with the ENV keys" do
    cloudflare = storage_config["cloudflare"]

    assert_equal "S3", cloudflare["service"]
    assert_equal "auto", cloudflare["region"]
    assert_equal true, cloudflare["force_path_style"]
    # Las credenciales vienen de ENV, nunca del repo.
    assert cloudflare.key?("access_key_id")
    assert cloudflare.key?("secret_access_key")
    assert cloudflare.key?("bucket")
    assert cloudflare.key?("endpoint")
  end
  test "the local and test services remain available" do
    config = storage_config

    assert_equal "Disk", config["local"]["service"]
    assert_equal "Disk", config["test"]["service"]
  end

  private

  # config/storage.yml completo (con los valores de ENV resueltos).
  def storage_config
    YAML.safe_load(
      ERB.new(Rails.root.join("config/storage.yml").read).result,
      aliases: true
    )
  end
end
