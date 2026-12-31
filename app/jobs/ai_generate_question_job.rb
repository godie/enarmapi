class AiGenerateQuestionJob < ApplicationJob
  queue_as :ai

  def perform(ai_job_id)
    perform_prompt_ai_job(ai_job_id, expected_kind: "generate_question") do |prompt|
      GenerativeAiService.generate_question(prompt)
    end
  end
end
