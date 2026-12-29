class AiGenerateClinicalCaseJob < ApplicationJob
  queue_as :ai

  def perform(ai_job_id, prompt:)
    ai_job = AiJob.find_by(id: ai_job_id)
    return unless ai_job

    return unless ai_job.claim_for_execution!
    ai_job.reload
    response = GenerativeAiService.generate_clinical_case(prompt)
    ai_job.mark_completed!(response)
  rescue GenerativeAiService::NotConfigured => e
    ai_job&.mark_failed!(e.message, error_status: 503)
  rescue GenerativeAiService::ParseFailed => e
    ai_job&.mark_failed!(e.message, error_status: 422)
  rescue StandardError => e
    Rails.logger.error("AiGenerateClinicalCaseJob(#{ai_job_id}) failed (#{e.class})")
    ai_job&.mark_failed!(GenerativeAiService::GENERATION_ERROR_MESSAGE, error_status: 422)
  end
end
