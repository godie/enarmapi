class AiGenerateClinicalCaseJob < ApplicationJob
  queue_as :ai

  def perform(ai_job_id)
    ai_job = claim_ai_job(ai_job_id, expected_kind: "generate_clinical_case")
    return unless ai_job

    response = GenerativeAiService.generate_clinical_case(ai_job_input(ai_job, "prompt").to_s)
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
