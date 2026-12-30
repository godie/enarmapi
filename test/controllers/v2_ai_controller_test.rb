require "test_helper"

class V2AiControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  fixtures :users, :categories

  setup do
    @admin = users(:admin)
    @user = users(:player_one)
    @other_user = users(:player_two)
    @category = categories(:one)
    V2AiController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new
    @prev_key = ENV["GOOGLE_API_KEY"]
    ENV["GOOGLE_API_KEY"] = "synthetic-test-key"
    clear_enqueued_jobs
  end

  teardown do
    V2AiController.rate_limit_store = nil
    @prev_key.nil? ? ENV.delete("GOOGLE_API_KEY") : ENV["GOOGLE_API_KEY"] = @prev_key
    clear_enqueued_jobs
  end

  def enqueue_and_poll(params:, headers: player_auth_headers(@user))
    post "/v2/ai/generate-flashcards", params: params, headers: headers
    assert_response :accepted
    enqueued = json_response
    assert enqueued["job_id"].present?
    assert_equal "queued", enqueued["status"]

    perform_enqueued_jobs

    get "/v2/ai/jobs/#{enqueued['job_id']}", headers: headers
    assert_response :success
    json_response
  end

  test "enqueues job with HTTP 202 and saves generated flashcards as waiting_approval by default" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "AI Front 1", "back" => "AI Back 1" },
      { "front" => "AI Front 2", "back" => "AI Back 2" }
    ])

    job_payload = nil
    assert_difference("Flashcard.count", 2) do
      assert_enqueued_with(job: AiGenerateFlashcardsJob) do
        post "/v2/ai/generate-flashcards",
          params: { topic: "Diabetes", count: 2, difficulty: "fácil" },
          headers: player_auth_headers(@user)
        assert_response :accepted
        job_payload = json_response
      end
      assert_equal "queued", job_payload["status"]
      perform_enqueued_jobs
    end

    get "/v2/ai/jobs/#{job_payload['job_id']}", headers: player_auth_headers(@user)
    assert_response :success
    job_status = json_response
    assert_equal "completed", job_status["status"]
    assert_equal "generate_flashcards", job_status["kind"]

    data = job_status["result"]
    assert_equal 2, data.size
    assert_equal "waiting_approval", data.first["status"]
    assert_equal "AI Front 1", data.first["front"]
  end

  test "links the generated flashcards to the current user" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "AI Front 1", "back" => "AI Back 1" }
    ])

    assert_difference("UserFlashcard.count", 1) do
      job = enqueue_and_poll(params: { topic: "Diabetes", count: 1 })
      assert_equal "completed", job["status"]
    end

    assert_equal @user.id, UserFlashcard.order(:id).last.user_id
  end

  test "saves category_id when specialty_id is provided and exposes card in flashcards and due endpoints" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "Cardio Q1", "back" => "Cardio A1" },
      { "front" => "Cardio Q2", "back" => "Cardio A2" }
    ])

    job = nil
    assert_difference("Flashcard.count", 2) do
      job = enqueue_and_poll(params: { topic: "IAMCEST", count: 2, specialty_id: @category.id })
    end

    assert_equal "completed", job["status"]
    data = job["result"]
    assert_equal 2, data.size
    assert_equal [ @category.id, @category.id ], data.map { |card| card["category_id"] }
    assert_equal [ "waiting_approval", "waiting_approval" ], data.map { |card| card["status"] }

    created_ids = data.map { |card| card["id"] }

    get "/flashcards", params: { category_id: @category.id }, headers: player_auth_headers(@user)
    assert_response :success
    listed_ids = json_response.map { |card| card["id"] }
    created_ids.each { |id| assert_includes listed_ids, id }

    get "/flashcards/due", headers: player_auth_headers(@user)
    assert_response :success
    due_flashcard_ids = json_response.map { |uf| uf["flashcard_id"] }
    created_ids.each { |id| assert_includes due_flashcard_ids, id }
  end

  test "saves category_id when camelCase specialtyId is provided" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "CamelCase Q", "back" => "CamelCase A" }
    ])

    job = nil
    assert_difference("Flashcard.count", 1) do
      job = enqueue_and_poll(params: { topic: "Arritmias", count: 1, specialtyId: @category.id })
    end

    assert_equal "completed", job["status"]
    assert_equal @category.id, job["result"].first["category_id"]
    assert_equal @category.id, Flashcard.order(:id).last.category_id
  end

  test "rejects invalid or nonexistent specialty_id without enqueuing or calling AI service" do
    GenerativeAiService.expects(:generate_flashcards).never

    [ 999_999, "abc", 0, -5 ].each do |invalid_id|
      assert_no_enqueued_jobs do
        assert_no_difference("Flashcard.count") do
          post "/v2/ai/generate-flashcards",
            params: { topic: "Diabetes", count: 1, specialty_id: invalid_id },
            headers: player_auth_headers(@user)
        end
      end

      assert_response :unprocessable_content
      assert json_response["error"].present?
    end
  end

  test "returns suggestions without persisting when save=false" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "AI Front 1", "back" => "AI Back 1" }
    ])

    job = nil
    assert_no_difference("Flashcard.count") do
      job = enqueue_and_poll(params: { topic: "Diabetes", count: 1, save: false })
    end

    assert_equal "completed", job["status"]
    data = job["result"]
    assert_equal 1, data.size
    assert_equal "AI Front 1", data.first["front"]
    assert_nil data.first["id"]
  end

  test "GET /v2/ai/jobs/:id enforces owner-scoped authorization" do
    ai_job = AiJob.create!(
      user: @user,
      kind: "generate_flashcards",
      status: "completed",
      result_payload: [ { "front" => "Private Q", "back" => "Private A" } ]
    )

    # Unauthenticated -> 401
    get "/v2/ai/jobs/#{ai_job.id}"
    assert_response :unauthorized

    # Owner -> 200
    get "/v2/ai/jobs/#{ai_job.id}", headers: player_auth_headers(@user)
    assert_response :success
    assert_equal ai_job.id, json_response["job_id"]
    assert_equal "completed", json_response["status"]

    # Another player -> 404
    get "/v2/ai/jobs/#{ai_job.id}", headers: player_auth_headers(@other_user)
    assert_response :not_found

    # Admin cannot read another player's non-admin flashcard job -> 404
    get "/v2/ai/jobs/#{ai_job.id}", headers: admin_auth_headers(@admin)
    assert_response :not_found

    # Unknown ID -> 404
    get "/v2/ai/jobs/999999", headers: player_auth_headers(@user)
    assert_response :not_found
  end

  test "returns 503 synchronously when AI service is not configured" do
    GenerativeAiService.stubs(:configured?).returns(false)

    assert_no_enqueued_jobs do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1 },
        headers: player_auth_headers(@user)
    end

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end

  test "requires a topic" do
    post "/v2/ai/generate-flashcards",
      params: { topic: "  " },
      headers: player_auth_headers(@user)

    assert_response :bad_request
    assert_equal "El tema es obligatorio", json_response["error"]
  end

  test "requires authentication" do
    post "/v2/ai/generate-flashcards", params: { topic: "Diabetes" }

    assert_response :unauthorized
  end

  test "rejects oversized topic without calling AI service" do
    GenerativeAiService.expects(:generate_flashcards).never

    assert_no_enqueued_jobs do
      post "/v2/ai/generate-flashcards",
        params: { topic: "a" * (V2AiController::MAX_TOPIC_LENGTH + 1), count: 1 },
        headers: player_auth_headers(@user)
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], V2AiController::MAX_TOPIC_LENGTH.to_s
  end

  test "rejects invalid difficulty without calling AI service" do
    GenerativeAiService.expects(:generate_flashcards).never

    assert_no_enqueued_jobs do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, difficulty: "extremo" },
        headers: player_auth_headers(@user)
    end

    assert_response :unprocessable_content
    assert json_response["error"].present?
  end

  test "normalizes unaccented and mixed-case difficulty values" do
    GenerativeAiService.expects(:generate_flashcards)
      .with("Diabetes", 1, "fácil")
      .returns([ { "front" => "Q1", "back" => "A1" } ])

    job1 = enqueue_and_poll(params: { topic: "Diabetes", count: 1, difficulty: "Facil", save: false })
    assert_equal "completed", job1["status"]

    GenerativeAiService.expects(:generate_flashcards)
      .with("Diabetes", 1, "difícil")
      .returns([ { "front" => "Q2", "back" => "A2" } ])

    job2 = enqueue_and_poll(params: { topic: "Diabetes", count: 1, difficulty: "DIFICIL", save: false })
    assert_equal "completed", job2["status"]
  end

  test "rejects persisting when user reaches pending flashcard cap" do
    V2AiController::MAX_PENDING_FLASHCARDS_PER_USER.times do |i|
      Flashcard.create!(front: "Q#{i}", back: "A#{i}", status: "waiting_approval", user: @user)
    end

    GenerativeAiService.expects(:generate_flashcards).never

    assert_no_enqueued_jobs do
      assert_no_difference("Flashcard.count") do
        post "/v2/ai/generate-flashcards",
          params: { topic: "Diabetes", count: 1 },
          headers: player_auth_headers(@user)
      end
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], V2AiController::MAX_PENDING_FLASHCARDS_PER_USER.to_s
  end

  test "allows save=false drafts even when user reaches pending flashcard cap" do
    V2AiController::MAX_PENDING_FLASHCARDS_PER_USER.times do |i|
      Flashcard.create!(front: "Q#{i}", back: "A#{i}", status: "waiting_approval", user: @user)
    end

    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "Draft Q", "back" => "Draft A" }
    ])

    job = nil
    assert_no_difference("Flashcard.count") do
      job = enqueue_and_poll(params: { topic: "Diabetes", count: 1, save: false })
    end

    assert_equal "completed", job["status"]
    assert_equal "Draft Q", job["result"].first["front"]
  end

  test "rate limits repeated requests per user with HTTP 429" do
    V2AiController::RATE_LIMIT_REQUESTS.times do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, save: false },
        headers: player_auth_headers(@user)
      assert_response :accepted
    end

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, save: false },
      headers: player_auth_headers(@user)

    assert_response :too_many_requests
    assert json_response["error"].present?

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, save: false },
      headers: player_auth_headers(@other_user)

    assert_response :accepted
  end

  test "rate limit resets after window expires" do
    V2AiController::RATE_LIMIT_REQUESTS.times do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, save: false },
        headers: player_auth_headers(@user)
      assert_response :accepted
    end

    post "/v2/ai/generate-flashcards",
      params: { topic: "Diabetes", count: 1, save: false },
      headers: player_auth_headers(@user)
    assert_response :too_many_requests

    travel(V2AiController::RATE_LIMIT_WINDOW + 1.second) do
      post "/v2/ai/generate-flashcards",
        params: { topic: "Diabetes", count: 1, save: false },
        headers: player_auth_headers(@user)
      assert_response :accepted
    end
  end

  test "bounds AI results to requested count when AI returns more items" do
    oversized_results = Array.new(10) { |i| { "front" => "Q#{i + 1}", "back" => "A#{i + 1}" } }
    GenerativeAiService.stubs(:generate_flashcards).returns(oversized_results)

    job = nil
    assert_difference("Flashcard.count", 2) do
      job = enqueue_and_poll(params: { topic: "Diabetes", count: 2 })
    end

    assert_equal "completed", job["status"]
    assert_equal 2, job["result"].size
    assert_equal [ "Q1", "Q2" ], job["result"].map { |c| c["front"] }
  end

  test "marks job failed without persisting when AI returns oversized flashcard text" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "x" * (AiGenerateFlashcardsJob::MAX_FLASHCARD_TEXT_LENGTH + 1), "back" => "Valid back" }
    ])

    job = nil
    assert_no_difference("Flashcard.count") do
      job = enqueue_and_poll(params: { topic: "Diabetes", count: 1 })
    end

    assert_equal "failed", job["status"]
    assert_equal "No se pudieron generar las flashcards", job["error"]
  end

  test "marks job failed without persisting when AI returns malformed results" do
    GenerativeAiService.stubs(:generate_flashcards).returns([
      { "front" => "Valid front", "back" => "   " }
    ])

    job = nil
    assert_no_difference("Flashcard.count") do
      job = enqueue_and_poll(params: { topic: "Diabetes", count: 1 })
    end

    assert_equal "failed", job["status"]
    assert_equal "No se pudieron generar las flashcards", job["error"]
  end

  test "marks job failed with neutral error without leaking provider URL or key" do
    secret_marker = "https://secret-provider.example/v1?key=sk-secret-123"
    GenerativeAiService.stubs(:generate_flashcards).raises(StandardError, "failed calling #{secret_marker}")

    job = enqueue_and_poll(params: { topic: "Diabetes", count: 1, save: false })
    assert_equal "failed", job["status"]
    assert_equal "No se pudieron generar las flashcards", job["error"]
    refute_includes job.to_json, secret_marker
  end

  test "marks job failed with error_status 503 and available false when AI becomes unconfigured" do
    GenerativeAiService.stubs(:generate_flashcards).raises(GenerativeAiService::NotConfigured, GenerativeAiService::MESSAGE)

    job = enqueue_and_poll(params: { topic: "Diabetes", count: 1, save: false })
    assert_equal "failed", job["status"]
    assert_equal 503, job["error_status"]
    assert_equal false, job["available"]
  end
end

class V2AiControllerConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    V2AiController.rate_limit_store = ActiveSupport::Cache::MemoryStore.new
    @prev_key = ENV["GOOGLE_API_KEY"]
    ENV["GOOGLE_API_KEY"] = "synthetic-test-key"
    @user = User.create!(
      email: "ai-concurrent-#{SecureRandom.hex(6)}@example.com",
      password: "password123",
      username: "aiconc_#{SecureRandom.hex(4)}"
    )
    @headers = player_auth_headers(@user)
  end

  teardown do
    V2AiController.rate_limit_store = nil
    @prev_key.nil? ? ENV.delete("GOOGLE_API_KEY") : ENV["GOOGLE_API_KEY"] = @prev_key
    if @user&.persisted?
      AiJob.where(user_id: @user.id).delete_all
      UserFlashcard.where(user_id: @user.id).delete_all
      Flashcard.where(user_id: @user.id).delete_all
      @user.destroy
    end
  end

  test "concurrent requests enforce rate limit atomically with MemoryStore" do
    thread_count = 4
    requests_per_thread = 4
    mutex = Mutex.new
    cv = ConditionVariable.new
    ready = 0
    statuses = []

    threads = thread_count.times.map do
      Thread.new do
        session = ActionDispatch::Integration::Session.new(Rails.application)

        mutex.synchronize do
          ready += 1
          if ready == thread_count
            cv.broadcast
          else
            cv.wait(mutex, 5)
          end
        end

        local_statuses = requests_per_thread.times.map do
          session.post "/v2/ai/generate-flashcards",
            params: { topic: "Diabetes", count: 1, save: false },
            headers: @headers
          session.response.status
        end

        mutex.synchronize { statuses.concat(local_statuses) }
      end
    end

    threads.each(&:join)

    assert_equal thread_count * requests_per_thread, statuses.size
    assert_equal V2AiController::RATE_LIMIT_REQUESTS, statuses.count(202)
    assert_equal (thread_count * requests_per_thread) - V2AiController::RATE_LIMIT_REQUESTS, statuses.count(429)
  end

  test "concurrent background jobs enforce pending flashcard cap atomically" do
    existing_count = V2AiController::MAX_PENDING_FLASHCARDS_PER_USER - 2
    existing_count.times do |i|
      Flashcard.create!(front: "Seed Q#{i}", back: "Seed A#{i}", status: "waiting_approval", user: @user)
    end

    thread_count = 4
    jobs = Array.new(thread_count) do
      AiJob.create!(user: @user, kind: "generate_flashcards", status: "queued",
                    input_payload: { "topic" => "Diabetes", "count" => 2,
                                     "difficulty" => "intermedio", "save" => true })
    end

    mutex = Mutex.new
    cv = ConditionVariable.new
    arrived = 0

    stub_generate = lambda do |_topic, _count, _difficulty|
      mutex.synchronize do
        arrived += 1
        if arrived == thread_count
          cv.broadcast
        else
          cv.wait(mutex, 5)
        end
      end
      # REPEATABLE-READ fijaria el contador antes de esperar el FOR UPDATE.
      ActiveRecord::Base.connection.execute("SET TRANSACTION ISOLATION LEVEL READ COMMITTED")

      [
        { "front" => "Concurrent Q1", "back" => "Concurrent A1" },
        { "front" => "Concurrent Q2", "back" => "Concurrent A2" }
      ]
    end

    GenerativeAiService.stub(:generate_flashcards, stub_generate) do
      threads = jobs.map do |job|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            AiGenerateFlashcardsJob.perform_now(job.id)
          end
        end
      end

      threads.each(&:join)
    end

    reloaded = jobs.map(&:reload)
    assert_equal 1, reloaded.count { |j| j.status == "completed" }
    assert_equal thread_count - 1, reloaded.count { |j| j.status == "failed" }
    assert_equal V2AiController::MAX_PENDING_FLASHCARDS_PER_USER,
      Flashcard.where(user: @user, status: "waiting_approval").count
  end
end
