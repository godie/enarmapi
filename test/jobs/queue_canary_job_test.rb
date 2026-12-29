require "test_helper"

class QueueCanaryJobTest < ActiveJob::TestCase
  test "canary job is consumable and logs no arguments" do
    assert_equal false, QueueCanaryJob.log_arguments
    assert_enqueued_with(job: QueueCanaryJob, queue: "default") do
      QueueCanaryJob.perform_later
    end
    assert_performed_jobs 1 do
      perform_enqueued_jobs
    end
  end
end
