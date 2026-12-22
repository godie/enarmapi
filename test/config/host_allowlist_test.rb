require "test_helper"
require "open3"
require "uri"
require Rails.root.join("config/host_allowlist")

class HostAllowlistTest < ActiveSupport::TestCase
  test "defaults to DEFAULT_HOSTS including the Render host when env vars are unset" do
    assert_equal %w[enarmapi.godieboy.com enarmapi.onrender.com], HostAllowlist.for_env({})
    assert_equal HostAllowlist::DEFAULT_HOSTS, HostAllowlist.for_env({})
    assert_nil HostAllowlist.warning({})
  end

  test "parses comma-separated ALLOWED_HOSTS, trims whitespace, lowercases, and deduplicates" do
    env = { "ALLOWED_HOSTS" => " ENARMAPI.GODIEBOY.COM , api.staging.godieboy.com:8443 , enarmapi.godieboy.com , " }
    assert_equal [ "enarmapi.godieboy.com", "api.staging.godieboy.com:8443" ], HostAllowlist.for_env(env)
    assert_nil HostAllowlist.warning(env)
  end

  test "derives host from HTTPS API_URL when ALLOWED_HOSTS is blank" do
    assert_equal [ "api.enarm.example.com" ],
      HostAllowlist.for_env({ "API_URL" => "https://API.ENARM.EXAMPLE.COM/" })
    assert_equal [ "api.enarm.example.com:8443" ],
      HostAllowlist.for_env({ "API_URL" => "https://api.enarm.example.com:8443/" })
    assert_nil HostAllowlist.warning({ "API_URL" => "https://api.enarm.example.com" })
  end

  test "ALLOWED_HOSTS takes precedence over API_URL" do
    env = {
      "ALLOWED_HOSTS" => "custom.godieboy.com",
      "API_URL" => "https://enarmapi.godieboy.com"
    }
    assert_equal [ "custom.godieboy.com" ], HostAllowlist.for_env(env)
    assert_nil HostAllowlist.warning(env)
  end

  test "ignores invalid entries in ALLOWED_HOSTS and warns without leaking raw values" do
    env = { "ALLOWED_HOSTS" => "enarmapi.godieboy.com, *.evil.com, https://secret.example.com/path" }
    assert_equal [ "enarmapi.godieboy.com" ], HostAllowlist.for_env(env)

    warning = HostAllowlist.warning(env)
    assert_includes warning, "ALLOWED_HOSTS"
    refute_includes warning, "evil.com"
    refute_includes warning, "secret.example.com"
  end

  test "falls back to DEFAULT_HOSTS when all ALLOWED_HOSTS entries are invalid" do
    env = { "ALLOWED_HOSTS" => "*, https://bad.example.com, user@host.com, bad_host:99999" }
    assert_equal HostAllowlist::DEFAULT_HOSTS, HostAllowlist.for_env(env)

    warning = HostAllowlist.warning(env)
    assert_includes warning, "ALLOWED_HOSTS"
    refute_includes warning, "bad.example.com"
  end

  test "falls back to DEFAULT_HOSTS when API_URL is non-HTTPS or malformed" do
    [
      "http://enarmapi.godieboy.com",
      "http://localhost:3000",
      "https://user:pass@enarmapi.godieboy.com",
      "https://enarmapi.godieboy.com/path",
      "not-a-url"
    ].each do |bad_api_url|
      env = { "API_URL" => bad_api_url }
      assert_equal HostAllowlist::DEFAULT_HOSTS, HostAllowlist.for_env(env),
        "Expected fallback for #{bad_api_url.inspect}"

      warning = HostAllowlist.warning(env)
      assert_includes warning, "API_URL"
      refute_includes warning, bad_api_url
    end
  end

  # ---- Real production boot verification ----

  def test_database_url
    c = ActiveRecord::Base.connection_db_config.configuration_hash
    credentials = [ c[:username], c[:password] ].map { |v| URI.encode_www_form_component(v.to_s) }.join(":")
    "mysql2://#{credentials}@#{c[:host]}:#{c[:port]}/#{c[:database]}"
  end

  def boot_env(extra = {})
    {
      "PATH" => ENV["PATH"],
      "GEM_HOME" => ENV["GEM_HOME"],
      "GEM_PATH" => ENV["GEM_PATH"],
      "RBENV_VERSION" => ENV["RBENV_VERSION"],
      "HOME" => ENV["HOME"],
      "RAILS_ENV" => "production",
      "SECRET_KEY_BASE" => "a" * 64,
      "DATABASE_URL" => test_database_url,
      "AWS_CONFIG_FILE" => "/dev/null",
      "AWS_SHARED_CREDENTIALS_FILE" => "/dev/null"
    }.merge(extra).compact
  end

  def boot_production(env, script)
    output, status = Open3.capture2e(
      env, "bin/rails", "runner", script,
      { unsetenv_others: true, chdir: Rails.root.to_s }
    )
    safe_output = output.gsub(env["DATABASE_URL"].to_s, "[DATABASE_URL]")
    assert status.success?, "Production boot failed:\n#{safe_output}"
    output
  end

  private :test_database_url, :boot_env, :boot_production

  test "production boots with configured config.hosts and /up host_authorization exclusion" do
    script = <<~RUBY
      req_up = ActionDispatch::Request.new("PATH_INFO" => "/up")
      req_api = ActionDispatch::Request.new("PATH_INFO" => "/achievements")
      exclude = Rails.application.config.host_authorization[:exclude]
      puts "HOSTS=\#{Rails.application.config.hosts.join(',')}"
      puts "EXCLUDE_UP=\#{exclude.call(req_up)}"
      puts "EXCLUDE_API=\#{exclude.call(req_api)}"
    RUBY

    default_output = boot_production(boot_env, script)
    assert_includes default_output, "HOSTS=enarmapi.godieboy.com,enarmapi.onrender.com"
    assert_includes default_output, "EXCLUDE_UP=true"
    assert_includes default_output, "EXCLUDE_API=false"

    custom_output = boot_production(
      boot_env("ALLOWED_HOSTS" => "api.enarm.example.com,backup.enarm.example.com"),
      script
    )
    assert_includes custom_output, "HOSTS=api.enarm.example.com,backup.enarm.example.com"
  end
end
