require "test_helper"

class V2AiJobsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @owner = users(:player_one)
    @other = users(:player_two)
    @admin = User.create!(username: "aijobsadmin", email: "aijobsadmin@example.com",
                          password: "password123", role: :admin)
  end

  test "polling requires authentication" do
    get "/v2/ai/jobs/1"

    assert_response :unauthorized
  end

  test "owner sees status, result and failure details of own jobs" do
    queued = AiJob.create!(user: @owner, kind: "generate_flashcards", status: "queued")
    completed = AiJob.create!(user: @owner, kind: "generate_flashcards", status: "completed",
                              result_payload: [ { "front" => "P", "back" => "R" } ])
    failed = AiJob.create!(user: @owner, kind: "generate_flashcards", status: "failed",
                           error_message: "No se pudieron generar las flashcards", error_status: 503)

    get "/v2/ai/jobs/#{queued.id}", headers: player_auth_headers(@owner)
    assert_response :success
    assert_equal({ "job_id" => queued.id, "kind" => "generate_flashcards", "status" => "queued" }, json_response)

    get "/v2/ai/jobs/#{completed.id}", headers: player_auth_headers(@owner)
    assert_response :success
    assert_equal "completed", json_response["status"]
    assert_equal [ { "front" => "P", "back" => "R" } ], json_response["result"]

    get "/v2/ai/jobs/#{failed.id}", headers: player_auth_headers(@owner)
    assert_response :success
    assert_equal "failed", json_response["status"]
    assert_equal "No se pudieron generar las flashcards", json_response["error"]
    assert_equal 503, json_response["error_status"]
    assert_equal false, json_response["available"]
  end

  test "other players and admins cannot read flashcard jobs of another user" do
    job = AiJob.create!(user: @owner, kind: "generate_flashcards", status: "completed",
                        result_payload: [ { "front" => "P", "back" => "R" } ])

    get "/v2/ai/jobs/#{job.id}", headers: player_auth_headers(@other)
    assert_response :not_found

    get "/v2/ai/jobs/#{job.id}", headers: admin_auth_headers(@admin)
    assert_response :not_found
  end

  test "admins can read admin-only AI jobs while other players get 404" do
    job = AiJob.create!(user: @owner, kind: "generate_clinical_case", status: "completed",
                        result_payload: { "name" => "Caso" })

    get "/v2/ai/jobs/#{job.id}", headers: player_auth_headers(@other)
    assert_response :not_found

    get "/v2/ai/jobs/#{job.id}", headers: admin_auth_headers(@admin)
    assert_response :success
    assert_equal "completed", json_response["status"]
    assert_equal({ "name" => "Caso" }, json_response["result"])
  end

  test "owner loses access to an admin job after demotion" do
    former_admin = User.create!(username: "demotedadmin", email: "demotedadmin@example.com",
                                password: "password123", role: :admin)
    job = AiJob.create!(user: former_admin, kind: "generate_clinical_case", status: "completed",
                        result_payload: { "name" => "Caso" })

    get "/v2/ai/jobs/#{job.id}", headers: admin_auth_headers(former_admin)
    assert_response :success

    former_admin.update!(role: :player)
    get "/v2/ai/jobs/#{job.id}", headers: player_auth_headers(former_admin)
    assert_response :not_found
  end

  test "creator of an admin job loses access to its result after demotion" do
    former_admin = User.create!(username: "demotedcreator", email: "demotedcreator@example.com",
                                password: "password123", role: :admin)
    job = AiJob.create!(user: former_admin, kind: "generate_question", status: "completed",
                        result_payload: { "question" => "Q?" })

    get "/v2/ai/jobs/#{job.id}", headers: admin_auth_headers(former_admin)
    assert_response :success

    former_admin.update!(role: :player)
    get "/v2/ai/jobs/#{job.id}", headers: player_auth_headers(former_admin)
    assert_response :not_found
  end

  test "missing job returns 404" do
    get "/v2/ai/jobs/999999", headers: player_auth_headers(@owner)

    assert_response :not_found
  end
end
