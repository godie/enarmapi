require "test_helper"

class AiJobAcceptanceTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  fixtures :users, :categories

  setup do
    @previous_stripe_flag = ENV["FEATURE_STRIPE"]
    ENV["FEATURE_STRIPE"] = "true"
    @previous_google_key = ENV["GOOGLE_API_KEY"]
    ENV["GOOGLE_API_KEY"] = "synthetic-test-key"
    @previous_adapter = ActiveJob::Base.queue_adapter
    clear_enqueued_jobs
  end

  teardown do
    ActiveJob::Base.queue_adapter = @previous_adapter
    ENV["FEATURE_STRIPE"] = @previous_stripe_flag
    @previous_google_key.nil? ? ENV.delete("GOOGLE_API_KEY") : ENV["GOOGLE_API_KEY"] = @previous_google_key
    clear_enqueued_jobs
  end

  test "only the job id reaches Solid Queue and argument logging is disabled" do
    assert_equal false, AiGenerateQuestionJob.log_arguments
    assert_equal false, AiGenerateFlashcardsJob.log_arguments
    assert_equal false, AiBulkCreateExamJob.log_arguments

    assert_enqueued_jobs 1, only: AiGenerateQuestionJob do
      post "/ai/generate_question", params: { prompt: "Texto sensible" }, headers: admin_auth_headers(users(:admin))
    end
    assert_response :accepted
    enqueued = ActiveJob::Base.queue_adapter.enqueued_jobs.last
    assert_equal [ AiJob.last.id ], enqueued[:args]
    assert_not_includes enqueued[:args].inspect, "Texto sensible"
    assert_equal({ "prompt" => "Texto sensible" }, AiJob.last.input_payload)

    assert_enqueued_jobs 1, only: AiGenerateFlashcardsJob do
      post "/v2/ai/generate-flashcards", params: { topic: "Tema sensible", count: 1 },
           headers: player_auth_headers(users(:player_one))
    end
    assert_response :accepted
    enqueued = ActiveJob::Base.queue_adapter.enqueued_jobs.last
    assert_equal [ AiJob.last.id ], enqueued[:args]
    assert_not_includes enqueued[:args].inspect, "Tema sensible"
    assert_equal "Tema sensible", AiJob.last.input_payload["topic"]
  end

  test "enqueue failure rolls back the job and does not report acceptance" do
    AiGenerateQuestionJob.stubs(:perform_later).raises(ActiveJob::EnqueueError.new("cola indisponible"))

    assert_no_difference("AiJob.count") do
      post "/ai/generate_question", params: { prompt: "Texto sensible" }, headers: admin_auth_headers(users(:admin))
    end
    assert_response :bad_gateway
    assert_not_includes response.body, "Texto sensible"
  end

  test "false return from perform_later rolls back the job" do
    AiGenerateQuestionJob.stubs(:perform_later).returns(false)

    assert_no_difference("AiJob.count") do
      post "/ai/generate_question", params: { prompt: "Texto sensible" }, headers: admin_auth_headers(users(:admin))
    end
    assert_response :bad_gateway
  end

  test "enqueue failure in bulk exam leaves no job or attachment" do
    AiBulkCreateExamJob.stubs(:perform_later).raises(ActiveJob::EnqueueError.new("cola indisponible"))
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    assert_no_difference([ "AiJob.count", "ActiveStorage::Blob.count" ]) do
      post "/ai/bulk_create_exam",
           params: { category_id: categories(:one).id, file: file },
           headers: admin_auth_headers(users(:admin))
    end
    assert_response :bad_gateway
  end

  test "enqueue failure in v2 generate flashcards rolls back and returns 502" do
    AiGenerateFlashcardsJob.stubs(:perform_later).raises(ActiveJob::EnqueueError.new("cola indisponible"))

    assert_no_difference("AiJob.count") do
      post "/v2/ai/generate-flashcards",
           params: { topic: "Tema sensible", count: 1 },
           headers: player_auth_headers(users(:player_one))
    end
    assert_response :bad_gateway
    assert_equal({ "error" => "No se pudo iniciar la generación" }, json_response)
    assert_not_includes response.body, "Tema sensible"
  end

  test "durable acceptance with real Solid Queue and readable attachment" do
    ActiveJob::Base.queue_adapter = :solid_queue
    admin = users(:admin)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    assert_difference("SolidQueue::Job.count", 1) do
      post "/ai/bulk_create_exam",
           params: { category_id: categories(:one).id, file: file },
           headers: admin_auth_headers(admin)
    end
    assert_response :accepted
    job = AiJob.find(json_response["job_id"])
    assert job.source_file.attached?
    assert_equal File.binread(Rails.root.join("test/fixtures/files/test.pdf")), job.source_file.download
    assert_solid_job = SolidQueue::Job.where(class_name: "AiBulkCreateExamJob").last
    assert_not_nil assert_solid_job
    assert_equal [ job.id ], assert_solid_job.arguments["arguments"]
  end

  test "durable acceptance rolls back when queue enqueue fails" do
    ActiveJob::Base.queue_adapter = :solid_queue
    AiGenerateQuestionJob.stubs(:perform_later).returns(false)

    assert_no_difference("AiJob.count") do
      post "/ai/generate_question", params: { prompt: "Texto sensible" },
           headers: admin_auth_headers(users(:admin))
    end
    assert_response :bad_gateway
  end

  test "a failed job releases its idempotency key so resubmission creates a new job" do
    headers = player_auth_headers(users(:player_one))
    post "/v2/ai/generate-flashcards", params: { topic: "Urgencias", count: 1 }, headers: headers
    assert_response :accepted
    failed_id = json_response["job_id"]
    AiJob.find(failed_id).update!(status: "failed", error_message: "Error de proveedor",
                                 completed_at: Time.current)

    assert_difference("AiJob.count", 1) do
      post "/v2/ai/generate-flashcards", params: { topic: "Urgencias", count: 1 }, headers: headers
      assert_response :accepted
    end
    assert_not_equal failed_id, json_response["job_id"]
    assert_nil AiJob.find(failed_id).reload.idempotency_key
    assert_not_nil AiJob.find(json_response["job_id"]).idempotency_key
  end

  test "completed job dedupes only for five minutes then allows a new job" do
    headers = player_auth_headers(users(:player_one))
    post "/v2/ai/generate-flashcards", params: { topic: "Urgencias", count: 1 }, headers: headers
    assert_response :accepted
    completed_id = json_response["job_id"]
    AiJob.find(completed_id).update!(status: "completed", completed_at: Time.current,
                                    result_payload: [ { "front" => "P", "back" => "R" } ])

    post "/v2/ai/generate-flashcards", params: { topic: "Urgencias", count: 1 }, headers: headers
    assert_response :accepted
    assert_equal completed_id, json_response["job_id"]

    AiJob.find(completed_id).update!(completed_at: 6.minutes.ago)
    assert_difference("AiJob.count", 1) do
      post "/v2/ai/generate-flashcards", params: { topic: "Urgencias", count: 1 }, headers: headers
      assert_response :accepted
    end
    assert_not_equal completed_id, json_response["job_id"]
    assert_nil AiJob.find(completed_id).reload.idempotency_key
  end

  test "database-enforced idempotency key survives completion and concurrent submissions" do
    user = users(:player_one)
    headers = player_auth_headers(user)
    first_id = nil
    assert_difference("AiJob.count", 1) do
      2.times do
        post "/v2/ai/generate-flashcards", params: { topic: "Urgencias", count: 1 }, headers: headers
        assert_response :accepted
        first_id ||= json_response["job_id"]
        assert_equal first_id, json_response["job_id"]
      end
    end
    AiJob.find(first_id).update!(status: "completed", completed_at: Time.current,
                                 result_payload: [ { "front" => "P", "back" => "R" } ])
    post "/v2/ai/generate-flashcards", params: { topic: "Urgencias", count: 1 }, headers: headers
    assert_response :accepted
    assert_equal first_id, json_response["job_id"]

    threads = 4.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          session = ActionDispatch::Integration::Session.new(Rails.application)
          session.post "/v2/ai/generate-flashcards",
            params: { topic: "Cardiologia", count: 1 }, headers: player_auth_headers(user)
          [ session.response.status, JSON.parse(session.response.body)["job_id"] ]
        end
      end
    end
    results = threads.map(&:value)
    assert_equal [ 202 ], results.map(&:first).uniq
    assert_equal 1, results.map(&:last).uniq.size
  end
end
