require "test_helper"

# FeatureFlags (PostHog server-side) y gating de la funcionalidad de especialistas.
class V2FeaturesControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    saved_keys = %w[FEATURE_SPECIALISTS FEATURE_STRIPE FEATURE_COUPONS POSTHOG_API_KEY POSTHOG_HOST]
    @saved_env = saved_keys.to_h { |k| [ k, ENV[k] ] }
    saved_keys.each { |k| ENV.delete(k) }
    @store = ActiveSupport::Cache::MemoryStore.new
    Rails.stubs(:cache).returns(@store)
    FeatureFlags.reset!
    @user = users(:player_one)
    @headers = player_auth_headers(@user)
  end

  teardown do
    @saved_env.each { |k, v| ENV[k] = v }
    FeatureFlags.reset!
  end

  test "flag is OFF by default and when PostHog is unconfigured" do
    assert_equal false, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: @user)
  end

  test "local env override controls the flag without PostHog only for authenticated users" do
    ENV["FEATURE_SPECIALISTS"] = "true"
    assert_equal true, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: @user)
    assert_equal false, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: nil)
    ENV["FEATURE_SPECIALISTS"] = "false"
    assert_equal false, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: @user)
  end

  test "FEATURE_SPECIALISTS override is ignored in production" do
    ENV["FEATURE_SPECIALISTS"] = "true"
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))
    assert_equal false, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: @user)
  end

  test "PostHog evaluation uses only the numeric user id as distinct_id and caches the result" do
    ENV["POSTHOG_API_KEY"] = "synthetic-project-key"
    ENV["POSTHOG_HOST"] = "https://posthog.synthetic.example"
    evaluations = stub("evaluations", get_flag: true)
    client = mock("posthog_client")
    client.expects(:evaluate_flags).with(@user.id.to_s, flag_keys: [ FeatureFlags::SPECIALISTS ]).once.returns(evaluations)
    PostHog::Client.stubs(:new).returns(client)

    2.times { assert_equal true, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: @user) }
  end

  test "PostHog evaluation does not enqueue $feature_flag_called events" do
    ENV["POSTHOG_API_KEY"] = "synthetic-project-key"
    ENV["POSTHOG_HOST"] = "https://posthog.synthetic.example"
    stub_request(:post, %r{posthog\.synthetic\.example/flags/}).to_return(
      status: 200,
      body: { flags: { FeatureFlags::SPECIALISTS => { key: FeatureFlags::SPECIALISTS, enabled: true } } }.to_json,
      headers: { "Content-Type" => "application/json" }
    )

    assert_equal true, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: @user)
    queue = FeatureFlags.client.instance_variable_get(:@queue)
    events = []
    events << queue.pop(true) until queue.empty?
    assert_empty events.select { |event| event[:event] == "$feature_flag_called" }
    assert_not_requested :post, %r{posthog\.synthetic\.example/batch}
  end

  test "couponsEnabled follows the coupons flag independently of stripe" do
    ENV["FEATURE_STRIPE"] = "false"
    ENV["FEATURE_COUPONS"] = "true"

    get "/v2/features", headers: @headers
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal false, body["stripeEnabled"]
    assert_equal true, body["couponsEnabled"]

    get "/v2/features"
    assert_equal false, JSON.parse(response.body)["couponsEnabled"]
  end

  test "stripe flag is evaluated server-side with only the numeric user id" do
    ENV["POSTHOG_API_KEY"] = "synthetic-project-key"
    ENV["POSTHOG_HOST"] = "https://posthog.synthetic.example"
    client = mock("posthog_client")
    client.expects(:evaluate_flags).with(@user.id.to_s, flag_keys: [ FeatureFlags::STRIPE ]).once.returns(stub(get_flag: true))
    PostHog::Client.stubs(:new).returns(client)

    assert_equal true, FeatureFlags.enabled?(FeatureFlags::STRIPE, user: @user)
  end

  test "PostHog client bounds remote evaluation with the SDK timeout and no retries" do
    ENV["POSTHOG_API_KEY"] = "synthetic-project-key"
    ENV["POSTHOG_HOST"] = "https://posthog.synthetic.example"
    PostHog::Client.expects(:new).with(
      has_entries(feature_flag_request_timeout_seconds: FeatureFlags::REQUEST_TIMEOUT,
                  feature_flag_request_max_retries: 0)
    ).returns(stub(evaluate_flags: stub(get_flag: true)))

    assert_equal true, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: @user)
  end

  test "PostHog errors or timeouts fail closed to OFF" do
    ENV["POSTHOG_API_KEY"] = "synthetic-project-key"
    ENV["POSTHOG_HOST"] = "https://posthog.synthetic.example"
    client = mock("posthog_client")
    client.stubs(:evaluate_flags).raises(StandardError, "unreachable")
    PostHog::Client.stubs(:new).returns(client)

    assert_equal false, FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: @user)
  end

  test "GET /v2/features returns false without a valid session" do
    get "/v2/features"
    assert_response :success
    assert_equal({ "specialistsEnabled" => false, "stripeEnabled" => false, "couponsEnabled" => false }, JSON.parse(response.body))
  end

  test "GET /v2/features returns false for a revoked token without returning 401" do
    ENV["FEATURE_SPECIALISTS"] = "true"
    ENV["FEATURE_STRIPE"] = "true"
    ENV["FEATURE_COUPONS"] = "true"

    revoked_token = JsonWebToken.encode(user_id: @user.id, player_id: @user.id, ver: @user.token_version)
    @user.update_column(:token_version, @user.token_version + 1)

    get "/v2/features", headers: { "Authorization" => "Bearer #{revoked_token}" }
    assert_response :success
    assert_equal({ "specialistsEnabled" => false, "stripeEnabled" => false, "couponsEnabled" => false }, JSON.parse(response.body))
  end

  test "GET /v2/features reflects each flag independently for the authenticated user" do
    get "/v2/features", headers: @headers
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal false, body["specialistsEnabled"]
    assert_equal false, body["stripeEnabled"]

    ENV["FEATURE_SPECIALISTS"] = "true"
    get "/v2/features", headers: @headers
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal true, body["specialistsEnabled"]
    assert_equal false, body["stripeEnabled"]

    ENV["FEATURE_SPECIALISTS"] = "false"
    ENV["FEATURE_STRIPE"] = "true"
    get "/v2/features", headers: @headers
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal false, body["specialistsEnabled"]
    assert_equal true, body["stripeEnabled"]
  end

  test "stripe flag is OFF for anonymous users and in production even with a local override" do
    ENV["FEATURE_STRIPE"] = "true"
    assert_equal false, FeatureFlags.enabled?(FeatureFlags::STRIPE, user: nil)

    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("production"))
    assert_equal false, FeatureFlags.enabled?(FeatureFlags::STRIPE, user: @user)
  end

  test "specialist endpoints respond as missing when the flag is OFF" do
    [ "/specialists", "/specialists/1" ].each do |path|
      get path
      assert_response :not_found, "anonimo #{path}"
      assert_equal({ "error" => "No se encontró el especialista solicitado.",
                     "error_code" => "record_not_found" }, JSON.parse(response.body))

      get path, headers: @headers
      assert_response :not_found, "autenticado #{path}"
    end
  end

  test "specialist index and show are reachable with the flag ON and an authenticated user" do
    specialist = User.create!(email: "flag-on@example.com", password: "password123",
                              username: "flag_on", role: :specialist)
    specialist.create_specialist_profile!(specialty: "Cardiología", bio: "Bio", is_verified: true)
    ENV["FEATURE_SPECIALISTS"] = "true"

    get "/specialists", headers: @headers
    assert_response :success
    assert_includes JSON.parse(response.body).map { |row| row["id"] }, specialist.id

    get "/specialists/#{specialist.id}", headers: @headers
    assert_response :success
    assert_equal specialist.id, JSON.parse(response.body)["id"]
  end

  test "specialist gate and authentication resolve the user only once per request" do
    ENV["FEATURE_SPECIALISTS"] = "true"
    token = JsonWebToken.encode(user_id: @user.id, ver: @user.token_version)
    JsonWebToken.expects(:decode).once.returns({ "user_id" => @user.id, "ver" => @user.token_version }.with_indifferent_access)
    User.expects(:find_by).once.with(id: @user.id).returns(@user)

    get "/specialists", headers: { "Authorization" => "Bearer #{token}" }
    assert_response :success
  end

  test "anonymous callers get a neutral 404 even when the local override is ON" do
    ENV["FEATURE_SPECIALISTS"] = "true"

    get "/v2/features"
    assert_equal({ "specialistsEnabled" => false, "stripeEnabled" => false, "couponsEnabled" => false }, JSON.parse(response.body))

    [ "/specialists", "/specialists/1" ].each do |path|
      get path
      assert_response :not_found, "anonimo #{path}"
      assert_equal "record_not_found", JSON.parse(response.body)["error_code"]
    end
  end

  test "public profile omits the verified badge when the flag is OFF and includes it only when ON and verified" do
    specialist = User.create!(email: "flag-spec@example.com", password: "password123",
                              username: "flag_spec", role: :specialist)
    specialist.create_specialist_profile!(specialty: "Cardiología", bio: "Bio", is_verified: true)
    unverified = User.create!(email: "flag-unver@example.com", password: "password123",
                              username: "flag_unver", role: :specialist)
    unverified.create_specialist_profile!(specialty: "Cardiología", bio: "Bio", is_verified: false)

    get "/v2/users/#{specialist.id}/public-profile", headers: @headers
    assert_response :success
    assert_not JSON.parse(response.body).key?("specialistVerified")

    ENV["FEATURE_SPECIALISTS"] = "true"
    get "/v2/users/#{specialist.id}/public-profile", headers: @headers
    assert_response :success
    assert_equal true, JSON.parse(response.body)["specialistVerified"]

    get "/v2/users/#{unverified.id}/public-profile", headers: @headers
    assert_response :success
    assert_not JSON.parse(response.body).key?("specialistVerified")
  end
end
