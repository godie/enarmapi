require "test_helper"
require Rails.root.join("config/host_allowlist")

class HostAuthorizationAndBlobUrlsTest < ActionDispatch::IntegrationTest
  fixtures :achievements, :categories, :users

  setup do
    @player = users(:player_one)
    @player_headers = player_auth_headers(@player)
    @category = Category.create!(name: "Host Auth Cat #{SecureRandom.hex(3)}")

    @achievement = achievements(:exams_completed_1)
    @achievement.icon.attach(
      io: File.open(Rails.root.join("test/fixtures/files/sample.png")),
      filename: "icon.png",
      content_type: "image/png"
    )
    UserAchievement.find_or_create_by!(user: @player, achievement: @achievement)

    @clinical_case = ClinicalCase.create!(
      name: "Caso Con Imagen Canonica",
      description: "Descripcion del caso",
      category: @category,
      user: @player,
      status: :published
    )
    @clinical_case.image.attach(
      io: File.open(Rails.root.join("test/fixtures/files/sample.png")),
      filename: "case.png",
      content_type: "image/png"
    )
  end

  test "production HostAuthorization rejects untrusted Host and X-Forwarded-Host with 403 and allows /up" do
    hosts = HostAllowlist.for_env({ "ALLOWED_HOSTS" => "enarmapi.godieboy.com" })
    exclude = ->(request) { request.path == "/up" }
    middleware = ActionDispatch::HostAuthorization.new(Rails.application, hosts, exclude: exclude)

    # Untrusted Host on GET /achievements -> 403
    status, _headers, _body = middleware.call(
      Rack::MockRequest.env_for("https://evil.example.com/achievements", "HTTP_HOST" => "evil.example.com")
    )
    assert_equal 403, status

    # Untrusted X-Forwarded-Host on GET /achievements -> 403
    status, _headers, _body = middleware.call(
      Rack::MockRequest.env_for(
        "https://enarmapi.godieboy.com/achievements",
        "HTTP_HOST" => "enarmapi.godieboy.com",
        "HTTP_X_FORWARDED_HOST" => "attacker.example.com"
      )
    )
    assert_equal 403, status

    # Untrusted Host on GET /clinical_cases/:id -> 403
    status, _headers, _body = middleware.call(
      Rack::MockRequest.env_for(
        "https://evil.example.com/clinical_cases/#{@clinical_case.id}",
        "HTTP_HOST" => "evil.example.com",
        "HTTP_AUTHORIZATION" => @player_headers["Authorization"]
      )
    )
    assert_equal 403, status

    # Untrusted X-Forwarded-Host on GET /clinical_cases/:id -> 403
    status, _headers, _body = middleware.call(
      Rack::MockRequest.env_for(
        "https://enarmapi.godieboy.com/clinical_cases/#{@clinical_case.id}",
        "HTTP_HOST" => "enarmapi.godieboy.com",
        "HTTP_X_FORWARDED_HOST" => "attacker.example.com",
        "HTTP_AUTHORIZATION" => @player_headers["Authorization"]
      )
    )
    assert_equal 403, status

    # Allowlisted Host on GET /achievements -> 200
    status, _headers, _body = middleware.call(
      Rack::MockRequest.env_for("https://enarmapi.godieboy.com/achievements", "HTTP_HOST" => "enarmapi.godieboy.com")
    )
    assert_equal 200, status

    # Excluded health check /up allows arbitrary container IP Host -> 200
    status, _headers, _body = middleware.call(
      Rack::MockRequest.env_for("http://10.0.0.42/up", "HTTP_HOST" => "10.0.0.42")
    )
    assert_equal 200, status
  end

  test "GET /achievements returns canonical API_URL icon_url regardless of Host and X-Forwarded-Host" do
    with_env("API_URL" => "https://enarmapi.godieboy.com") do
      get "/achievements", headers: {
        "Host" => "evil.example.com:8443",
        "X-Forwarded-Host" => "attacker.example.com"
      }
      assert_response :success

      item = JSON.parse(response.body).find { |a| a["id"] == @achievement.id }
      assert_not_nil item
      assert_match %r{\Ahttps://enarmapi\.godieboy\.com/rails/active_storage/blobs/}, item["icon_url"]
      refute_includes item["icon_url"], "evil.example.com"
      refute_includes item["icon_url"], "attacker.example.com"
      refute_includes item["icon_url"], ":8443"
    end
  end

  test "GET /clinical_cases/:id returns canonical API_URL image_url regardless of Host and X-Forwarded-Host" do
    with_env("API_URL" => "https://enarmapi.godieboy.com") do
      get "/clinical_cases/#{@clinical_case.id}", headers: @player_headers.merge(
        "Host" => "evil.example.com:8443",
        "X-Forwarded-Host" => "attacker.example.com"
      )
      assert_response :success

      body = JSON.parse(response.body)
      assert_match %r{\Ahttps://enarmapi\.godieboy\.com/rails/active_storage/blobs/}, body["image_url"]
      refute_includes body["image_url"], "evil.example.com"
      refute_includes body["image_url"], "attacker.example.com"
      refute_includes body["image_url"], ":8443"
    end
  end

  test "GET /users/:user_id/achievements returns canonical API_URL icon_url regardless of Host and X-Forwarded-Host" do
    with_env("API_URL" => "https://enarmapi.godieboy.com") do
      get "/users/#{@player.id}/achievements", headers: @player_headers.merge(
        "Host" => "evil.example.com:8443",
        "X-Forwarded-Host" => "attacker.example.com"
      )
      assert_response :success

      item = JSON.parse(response.body).find { |a| a["id"] == @achievement.id }
      assert_not_nil item
      assert_match %r{\Ahttps://enarmapi\.godieboy\.com/rails/active_storage/blobs/}, item["icon_url"]
      refute_includes item["icon_url"], "evil.example.com"
      refute_includes item["icon_url"], "attacker.example.com"
    end
  end

  test "GET /v2/images/bank returns canonical API_URL url regardless of Host and X-Forwarded-Host" do
    with_env("API_URL" => "https://enarmapi.godieboy.com") do
      get "/v2/images/bank", headers: @player_headers.merge(
        "Host" => "evil.example.com:8443",
        "X-Forwarded-Host" => "attacker.example.com"
      )
      assert_response :success

      image = JSON.parse(response.body)["images"].find { |img| img["id"] == "img#{@clinical_case.id}" }
      assert_not_nil image
      assert_match %r{\Ahttps://enarmapi\.godieboy\.com/rails/active_storage/blobs/}, image["url"]
      refute_includes image["url"], "evil.example.com"
      refute_includes image["url"], "attacker.example.com"
    end
  end

  test "invalid API_URL returns nil blob URLs instead of reflecting untrusted Host" do
    with_env("API_URL" => "http://evil.example.com") do
      get "/achievements", headers: { "Host" => "evil.example.com" }
      assert_response :success

      item = JSON.parse(response.body).find { |a| a["id"] == @achievement.id }
      assert_not_nil item
      assert_nil item["icon_url"]
    end
  end

  private

  def with_env(overrides)
    previous = overrides.keys.to_h { |k| [ k, ENV[k] ] }
    overrides.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    yield
  ensure
    previous.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end
end
