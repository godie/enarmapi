# frozen_string_literal: true

# Endpoints de administracion del programa de especialistas, ocultos tras el
# flag 'specialists' (default OFF): sin flag responden 404 neutral.
class V2AdminSpecialistsController < ApplicationController
  before_action :require_specialists_enabled!
  before_action :authenticate_admin!

  # Registrado despues de authenticate_admin!: el limite es por admin autenticado.
  rate_limit to: 30, within: 1.minute,
    only: %i[invitations create_invitation applications show_application approve reject revoke],
    name: "admin_specialists", store: RATE_LIMIT_STORE_PROXY,
    by: -> { Current.user&.id }, with: RATE_LIMIT_RESPONSE

  INVITATION_TTL = 7.days
  NOT_FOUND_RESPONSE = {
    error: "No se encontró el especialista solicitado.", error_code: "record_not_found"
  }.freeze

  # GET /v2/admin/specialists/invitations
  def invitations
    rows = SpecialistInvitation.order(created_at: :desc, id: :desc).limit(100)
    render json: { invitations: rows.map { |invitation| invitation_json(invitation) } }
  end

  # POST /v2/admin/specialists/invitations
  def create_invitation
    raw_token, invitation = SpecialistInvitationToken.issue(created_by: Current.user, expires_in: INVITATION_TTL)
    render json: invitation_json(invitation).merge(token: raw_token), status: :created
  end

  # GET /v2/admin/specialists/applications?status=pending
  def applications
    status = params[:status].presence || "pending"
    return render json: { error: "Estado inválido" }, status: :bad_request unless SpecialistApplication.statuses.key?(status)

    rows = SpecialistApplication.where(status: status).includes(:user)
                                .order(created_at: :desc, id: :desc).limit(100)
    render json: { applications: rows.map { |application| application_json(application) } }
  end

  # GET /v2/admin/specialists/applications/:id
  def show_application
    application = SpecialistApplication.find_by(id: params[:id])
    return render json: NOT_FOUND_RESPONSE, status: :not_found unless application

    render json: { application: application_json(application) }
  end

  # POST /v2/admin/specialists/applications/:id/approve
  def approve
    transition_application(:approve)
  end

  # POST /v2/admin/specialists/applications/:id/reject
  def reject
    reason = params[:rejection_reason].to_s.strip
    return render json: { error: "Se requiere un motivo de rechazo" }, status: :unprocessable_content if reason.empty?

    transition_application(:reject, reason: reason)
  end

  # POST /v2/admin/specialists/applications/:id/revoke
  def revoke
    transition_application(:revoke)
  end

  private

  def require_specialists_enabled!
    resolve_current_user!
    return if FeatureFlags.enabled?(FeatureFlags::SPECIALISTS, user: Current.user)

    render json: NOT_FOUND_RESPONSE, status: :not_found
  end

  # Transicion atomica con bloqueo de fila por usuario (orden estable usuario ->
  # solicitud) y auditoria separada de aprobacion y decision mas reciente.
  def transition_application(action, reason: nil)
    expected_status = action == :revoke ? :approved : :pending
    result = :not_found

    SpecialistApplication.transaction do
      target = SpecialistApplication.select(:user_id).find_by(id: params[:id], status: expected_status)
      next unless target

      user = User.lock.find(target.user_id)
      application = SpecialistApplication.lock.find_by(id: params[:id], status: expected_status)
      next unless application

      case action
      when :approve
        # Bajo el bloqueo del usuario, solo se aprueba a jugadores sin otra
        # aprobacion vigente; cualquier otro rol produce conflicto sin escribir.
        unless user.player? && !SpecialistApplication.exists?(user_id: user.id, status: :approved)
          result = :conflict
          raise ActiveRecord::Rollback
        end
        now = Time.current
        application.update!(status: :approved, reviewer: Current.user, reviewed_at: now,
                            approved_by_id: Current.user.id, approved_at: now)
        user.update!(role: :specialist)
        profile = user.specialist_profile
        profile.update!(is_verified: true) if profile
      when :reject
        application.update!(status: :rejected, rejection_reason: reason,
                            reviewer: Current.user, reviewed_at: Time.current)
      when :revoke
        application.update!(status: :revoked, reviewer: Current.user, reviewed_at: Time.current)
        unless SpecialistApplication.exists?(user_id: user.id, status: :approved)
          user.update!(role: :player) if user.specialist?
          profile = user.specialist_profile
          profile.update!(is_verified: false) if profile
        end
      end
      result = application_json(application)
    end

    case result
    when :not_found
      render json: NOT_FOUND_RESPONSE, status: :not_found
    when :conflict
      render json: { error: "El usuario no puede aprobarse con su rol actual o ya tiene una aprobación vigente" }, status: :conflict
    else
      render json: result
    end
  end

  # No se expone ni el digest ni el texto del token ni la cedula cifrada.
  def invitation_json(invitation)
    {
      id: invitation.id,
      expires_at: invitation.expires_at,
      used_at: invitation.used_at,
      created_by_id: invitation.created_by_id,
      created_at: invitation.created_at
    }
  end

  def application_json(application)
    {
      id: application.id,
      user_id: application.user_id,
      username: application.user&.username,
      invitation_id: application.invitation_id,
      status: application.status,
      rejection_reason: application.rejection_reason,
      reviewed_by_id: application.reviewed_by_id,
      reviewed_at: application.reviewed_at,
      approved_by_id: application.approved_by_id,
      approved_at: application.approved_at,
      created_at: application.created_at,
      cedula_present: application[:ciphertext_cedula].present?
    }
  end
end
