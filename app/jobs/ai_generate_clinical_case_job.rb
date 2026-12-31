class AiGenerateClinicalCaseJob < ApplicationJob
  queue_as :ai

  def perform(ai_job_id)
    perform_prompt_ai_job(ai_job_id, expected_kind: "generate_clinical_case") do |prompt|
      GenerativeAiService.generate_clinical_case(prompt)
    end
  end
end
