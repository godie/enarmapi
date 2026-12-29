class AiJobsCleanupJob < ApplicationJob
  queue_as :default

  def perform(retention_seconds: AiJob::DEFAULT_RETENTION.to_i)
    # Reconcilia trabajos abandonados por reinicios del worker.
    AiJob.stale_running.find_each do |ai_job|
      ai_job.mark_failed!("El trabajo de IA no finalizó a tiempo", error_status: 422)
    end

    cutoff = Time.current - retention_seconds.to_i.seconds
    AiJob.expired_for_cleanup(cutoff).find_each do |ai_job|
      ai_job.destroy!
    end
  end
end
