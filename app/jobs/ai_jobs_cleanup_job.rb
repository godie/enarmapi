class AiJobsCleanupJob < ApplicationJob
  queue_as :default

  def perform(retention_seconds: AiJob::DEFAULT_RETENTION.to_i)
    cutoff = Time.current - retention_seconds.to_i.seconds
    AiJob.expired_for_cleanup(cutoff).find_each do |ai_job|
      ai_job.source_file.purge if ai_job.source_file.attached?
      ai_job.destroy!
    end
  end
end
