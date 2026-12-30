class ApplicationJob < ActiveJob::Base
  # Los argumentos pueden contener prompts o datos de entrada del usuario:
  # no se registran en logs ni en la tabla de argumentos de Solid Queue.
  self.log_arguments = false

  private

  # Reclamo atomico de la entrega y verificacion del tipo y rol vigente antes de
  # ejecutar cualquier trabajo de IA. Devuelve nil si no debe ejecutarse.
  def claim_ai_job(ai_job_id, expected_kind:)
    ai_job = AiJob.find_by(id: ai_job_id)
    return nil unless ai_job&.claim_for_execution!

    ai_job.reload
    unless ai_job.kind == expected_kind && (!ai_job.admin_job? || ai_job.user&.admin?)
      ai_job.mark_failed!("No autorizado para ejecutar este trabajo", error_status: 403)
      return nil
    end

    ai_job
  end

  def ai_job_input(ai_job, key, default = nil)
    ai_job.input_payload.is_a?(Hash) ? ai_job.input_payload[key] : default
  end

  def perform_prompt_ai_job(ai_job_id, expected_kind:)
    ai_job = claim_ai_job(ai_job_id, expected_kind: expected_kind)
    return unless ai_job

    response = yield(ai_job_input(ai_job, "prompt").to_s)
    ai_job.mark_completed!(response)
  rescue GenerativeAiService::NotConfigured => e
    ai_job&.mark_failed!(e.message, error_status: 503)
  rescue GenerativeAiService::ParseFailed => e
    ai_job&.mark_failed!(e.message, error_status: 422)
  rescue StandardError => e
    Rails.logger.error("#{self.class.name}(#{ai_job_id}) failed (#{e.class})")
    ai_job&.mark_failed!(GenerativeAiService::GENERATION_ERROR_MESSAGE, error_status: 422)
  end
end
