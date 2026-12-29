class AiJob < ApplicationRecord
  KINDS = %w[
    generate_flashcards
    bulk_create_exam
    generate_question
    generate_clinical_case
  ].freeze
  ADMIN_KINDS = %w[
    bulk_create_exam
    generate_question
    generate_clinical_case
  ].freeze
  STATUSES = %w[queued running completed failed].freeze
  TERMINAL_STATUSES = %w[completed failed].freeze
  DEFAULT_RETENTION = 24.hours
  STALE_RUNNING_AFTER = 1.hour
  RESUBMISSION_WINDOW = 1.hour

  belongs_to :user
  has_one_attached :source_file

  before_destroy :purge_source_file

  validates :kind, presence: true, inclusion: { in: KINDS }
  validates :status, presence: true, inclusion: { in: STATUSES }

  scope :expired_for_cleanup, ->(cutoff = DEFAULT_RETENTION.ago) {
    where(status: TERMINAL_STATUSES).where("updated_at < ?", cutoff)
  }
  scope :stale_running, ->(cutoff = STALE_RUNNING_AFTER.ago) {
    where(status: "running").where("started_at < ?", cutoff)
  }
  scope :active_since, ->(cutoff = RESUBMISSION_WINDOW.ago) {
    where(status: %w[queued running]).where("created_at > ?", cutoff)
  }

  def admin_job?
    ADMIN_KINDS.include?(kind)
  end

  # Los trabajos de administracion requieren rol admin vigente incluso para
  # quien los creo: una degradacion de rol no debe entregar su resultado,
  # mientras que otros administradores si pueden consultarlos.
  def accessible_by?(actor)
    return false unless actor
    return actor.admin? && (user_id == actor.id || admin_job?) if admin_job?

    user_id == actor.id
  end

  # Reclamo atomico: solo la primera entrega puede pasar a running. Evita
  # ejecuciones duplicadas por reentrega o reinicio del worker.
  def claim_for_execution!(now: Time.current)
    self.class.where(id: id, status: "queued")
              .update_all(status: "running", started_at: now, updated_at: now) == 1
  end

  def mark_completed!(payload)
    return false unless status == "running"

    self.class.where(id: id, status: "running")
              .update_all(status: "completed", result_payload: payload, error_message: nil,
                          error_status: nil, completed_at: Time.current, updated_at: Time.current) == 1
  end

  def mark_failed!(message, error_status: 422)
    return false if terminal?

    self.class.where(id: id).where.not(status: TERMINAL_STATUSES)
              .update_all(status: "failed", result_payload: nil, error_message: message,
                          error_status: error_status, completed_at: Time.current, updated_at: Time.current) == 1
  end

  def terminal?
    TERMINAL_STATUSES.include?(status)
  end

  def as_status_json
    payload = {
      job_id: id,
      kind: kind,
      status: status
    }
    if status == "completed"
      payload[:result] = result_payload
    elsif status == "failed"
      payload[:error] = error_message
      payload[:error_status] = error_status if error_status.present?
      payload[:available] = false if error_status == 503
    end
    payload
  end

  private

  def purge_source_file
    source_file.purge if source_file.attached?
  end
end
