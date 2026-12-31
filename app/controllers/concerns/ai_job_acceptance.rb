# Aceptacion durable de trabajos de IA: la entrada sensible se guarda en
# AiJob#input_payload y solo se encola el ID, sin argumentos en logs ni en
# Solid Queue. La clave de idempotencia se conserva hasta la expiracion del
# registro para que reintentos y envios concurrentes devuelvan el mismo trabajo.
module AiJobAcceptance
  extend ActiveSupport::Concern

  COMPLETED_DEDUPE_WINDOW = 5.minutes
  class EnqueueUnavailable < StandardError; end

  included do
    rescue_from EnqueueUnavailable, with: :render_enqueue_unavailable
  end

  private

  def accept_ai_job(kind:, input_payload:, job_class:, file: nil, filename: nil, content_type: nil)
    payload_json = AiJob.type_for_attribute("input_payload").serialize(input_payload)
    # MySQL 8.0 no tiene JSON_EQUALS: se compara el JSON canonico (claves
    # ordenadas, sin espacios) para derivar una clave estable por usuario/kind.
    canonical = JSON.generate(JSON.parse(payload_json).sort.to_h)
    key = Digest::SHA256.hexdigest("#{kind}:#{canonical}")
    now = Time.current
    # Los trabajos fallidos no bloquean un reenvio: se libera su clave y se
    # genera una nueva para el intento siguiente.
    AiJob.where(user: Current.user, status: "failed", idempotency_key: key)
        .update_all(idempotency_key: nil, updated_at: now)
    # Los completados solo deduplican durante una ventana breve; pasada esa
    # ventana se libera la clave y el reenvio crea un trabajo nuevo.
    AiJob.where(user: Current.user, status: "completed", idempotency_key: key)
        .where("completed_at < ?", COMPLETED_DEDUPE_WINDOW.ago)
        .update_all(idempotency_key: nil, updated_at: now)

    existing = AiJob.find_by(user: Current.user, idempotency_key: key)
    return existing if existing

    begin
      ActiveRecord::Base.transaction do
        ai_job = AiJob.create!(user: Current.user, kind: kind, status: "queued",
                               input_payload: input_payload, idempotency_key: key)
        ai_job.source_file.attach(io: file, filename: filename, content_type: content_type) if file
        enqueued = job_class.perform_later(ai_job.id)
        unless enqueued && (!enqueued.respond_to?(:job_id) || enqueued.job_id.present?)
          raise ActiveJob::EnqueueError, "No se pudo encolar #{job_class}"
        end
        ai_job
      end
    rescue ActiveRecord::RecordNotUnique
      AiJob.find_by!(user: Current.user, idempotency_key: key)
    rescue ActiveJob::EnqueueError => e
      Rails.logger.error("AI job enqueue failed (#{e.class})")
      raise EnqueueUnavailable if response_body.nil?
      nil
    end
  end

  def render_ai_acceptance(ai_job)
    return render_enqueue_unavailable if ai_job.nil?

    render json: { job_id: ai_job.id, status: ai_job.status }, status: :accepted
  end

  def render_enqueue_unavailable
    render json: { error: "No se pudo iniciar la generación" }, status: :bad_gateway
  end
end
