# frozen_string_literal: true

# Flujo del jugador para especialistas, oculto tras el flag 'specialists'
# (default OFF): sin flag responde 404 neutral.
class V2SpecialistApplicationsController < ApplicationController
  include SpecialistsFeatureGate

  before_action :authenticate_user!

  rate_limit to: 5, within: 10.minutes, only: [ :accept_invitation ],
    name: "specialist_invitation_accept", store: RATE_LIMIT_STORE_PROXY,
    by: -> { Current.user&.id }, with: RATE_LIMIT_RESPONSE

  CEDULA_FORMAT = /\A\d{5,32}\z/

  # POST /v2/specialists/invitations/accept
  # Token y cedula se leen solo del cuerpo (nunca de la query) y se validan
  # antes de consumir la invitacion. La consumicion y la creacion comparten
  # transaccion: si la solicitud no es valida, el token no se consume.
  def accept_invitation
    body = request.request_parameters
    token = body["token"].presence || body["invitation_token"].presence
    return render_specialist_not_found if token.blank?

    cedula = body["cedula"]
    cedula = cedula.strip if cedula.is_a?(String)
    unless cedula.is_a?(String) && cedula.match?(CEDULA_FORMAT)
      return render json: { error: "Cédula inválida" }, status: :unprocessable_content
    end

    application = nil
    ActiveRecord::Base.transaction do
      invitation = SpecialistInvitationToken.consume(token)
      raise ActiveRecord::Rollback if invitation.nil?

      application = SpecialistApplication.create!(
        user: Current.user, invitation: invitation, cedula: cedula
      )
    end

    if application.nil? || application.new_record?
      return render_specialist_not_found
    end

    render json: {
      application: {
        id: application.id, status: application.status, created_at: application.created_at
      }
    }, status: :created
  rescue ActiveRecord::RecordInvalid => e
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_content
  rescue ActiveRecord::RecordNotUnique
    render json: { errors: [ "Ya tienes una solicitud pendiente" ] }, status: :unprocessable_content
  end

  # GET /v2/specialists/applications/me
  def my_application
    application = SpecialistApplication.where(user: Current.user)
                                       .order(created_at: :desc, id: :desc).first
    return render json: { application: nil } unless application

    render json: {
      application: {
        id: application.id,
        status: application.status,
        rejection_reason: application.rejection_reason,
        created_at: application.created_at,
        reviewed_at: application.reviewed_at
      }
    }
  end
end
