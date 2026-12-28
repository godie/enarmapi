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

  belongs_to :user
  has_one_attached :source_file

  validates :kind, presence: true, inclusion: { in: KINDS }
  validates :status, presence: true, inclusion: { in: STATUSES }

  scope :expired_for_cleanup, ->(cutoff = DEFAULT_RETENTION.ago) {
    where(status: TERMINAL_STATUSES).where("updated_at < ?", cutoff)
  }

  def admin_job?
    ADMIN_KINDS.include?(kind)
  end

  def accessible_by?(actor)
    return false unless actor

    return true if user_id == actor.id

    actor.admin? && admin_job?
  end

  def mark_running!
    update!(status: "running", started_at: Time.current)
  end

  def mark_completed!(payload)
    update!(
      status: "completed",
      result_payload: payload,
      error_message: nil,
      error_status: nil,
      completed_at: Time.current
    )
  end

  def mark_failed!(message, error_status: 422)
    update!(
      status: "failed",
      result_payload: nil,
      error_message: message,
      error_status: error_status,
      completed_at: Time.current
    )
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
end
