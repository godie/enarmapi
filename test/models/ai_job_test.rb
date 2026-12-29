require "test_helper"

class AiJobTest < ActiveSupport::TestCase
  fixtures :users

  setup do
    @user = users(:player_one)
  end

  test "destroying a user deletes queued jobs and purges attached input" do
    job = AiJob.create!(user: @user, kind: "bulk_create_exam", status: "queued")
    job.source_file.attach(io: StringIO.new("%PDF-1.4\n%%EOF\n"), filename: "exam.pdf",
                           content_type: "application/pdf")
    blob_id = job.source_file.blob_id
    assert ActiveStorage::Blob.exists?(blob_id)

    @user.destroy!

    assert_not AiJob.exists?(job.id)
    assert_not ActiveStorage::Blob.exists?(blob_id)
  end

  test "expired_for_cleanup bounds payload retention for never-started queued jobs" do
    stale = AiJob.create!(user: @user, kind: "generate_question", status: "queued",
                          input_payload: { "prompt" => "Texto sensible" },
                          created_at: 2.hours.ago)
    fresh = AiJob.create!(user: @user, kind: "generate_question", status: "queued",
                          input_payload: { "prompt" => "Texto reciente" })

    assert_includes AiJob.expired_for_cleanup, stale
    assert_not_includes AiJob.expired_for_cleanup, fresh
  end

  test "claim_for_execution! only lets the first delivery start a job" do
    job = AiJob.create!(user: @user, kind: "generate_flashcards", status: "queued")

    assert job.reload.claim_for_execution!
    assert_not job.reload.claim_for_execution!
    assert_equal "running", job.reload.status
    assert_not_nil job.started_at
  end

  test "terminal transitions are guarded against late deliveries" do
    job = AiJob.create!(user: @user, kind: "generate_flashcards", status: "completed",
                        result_payload: [ { "front" => "P", "back" => "R" } ])

    assert_not job.reload.mark_completed!([ { "front" => "Otro", "back" => "Otro" } ])
    assert_not job.reload.mark_failed!("Tarde", error_status: 422)
    assert_equal [ { "front" => "P", "back" => "R" } ], job.reload.result_payload
    assert_equal "completed", job.status
  end

  test "stale_running identifies abandoned jobs for reconciliation" do
    job = AiJob.create!(user: @user, kind: "generate_flashcards", status: "running",
                        started_at: 2.hours.ago)
    fresh = AiJob.create!(user: @user, kind: "generate_flashcards", status: "running",
                          started_at: 10.minutes.ago)

    assert_includes AiJob.stale_running, job
    assert_not_includes AiJob.stale_running, fresh
  end
end
