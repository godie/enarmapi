require "test_helper"

class AiJobsCleanupJobTest < ActiveJob::TestCase
  fixtures :users

  test "purges expired completed and failed AI jobs and their temporary PDF blobs while keeping active and recent jobs" do
    user = users(:admin)

    expired_completed = AiJob.create!(
      user: user,
      kind: "bulk_create_exam",
      status: "completed",
      result_payload: { "exam_name" => "Old" }
    )
    expired_completed.source_file.attach(
      io: StringIO.new("%PDF-1.4\nold"),
      filename: "old.pdf",
      content_type: "application/pdf"
    )
    expired_completed.update_columns(updated_at: 25.hours.ago)

    expired_failed = AiJob.create!(
      user: user,
      kind: "generate_flashcards",
      status: "failed",
      error_message: "No se pudieron generar las flashcards"
    )
    expired_failed.update_columns(updated_at: 30.hours.ago)

    recent_completed = AiJob.create!(
      user: user,
      kind: "generate_flashcards",
      status: "completed",
      result_payload: [ { "front" => "Q", "back" => "A" } ]
    )

    old_queued = AiJob.create!(
      user: user,
      kind: "generate_flashcards",
      status: "queued"
    )
    old_queued.update_columns(updated_at: 30.hours.ago)

    assert_difference("AiJob.count", -2) do
      AiJobsCleanupJob.perform_now
    end

    assert_nil AiJob.find_by(id: expired_completed.id)
    assert_nil AiJob.find_by(id: expired_failed.id)
    assert_not_nil AiJob.find_by(id: recent_completed.id)
    assert_not_nil AiJob.find_by(id: old_queued.id)
  end

  test "reconciles abandoned running jobs as failed" do
    user = users(:admin)
    abandoned = AiJob.create!(user: user, kind: "generate_flashcards", status: "running",
                              started_at: 2.hours.ago)
    fresh = AiJob.create!(user: user, kind: "generate_flashcards", status: "running",
                          started_at: 5.minutes.ago)

    AiJobsCleanupJob.perform_now

    assert_equal "failed", abandoned.reload.status
    assert_equal 422, abandoned.error_status
    assert_equal "running", fresh.reload.status
  end
end
