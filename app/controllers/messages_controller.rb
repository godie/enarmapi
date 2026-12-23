class MessagesController < ApplicationController
  DEFAULT_PER_PAGE = 50

  before_action :authenticate_user!

  # Registrado DESPUES de authenticate_user!: Current.user ya esta cargado y
  # el limite de envio se aplica por usuario autenticado.
  rate_limit to: 30, within: 1.minute, only: :create, name: "create_message",
    store: RATE_LIMIT_STORE_PROXY, by: -> { Current.user&.id }, with: RATE_LIMIT_RESPONSE

  # GET /messages
  # List recent conversations
  def index
    # This is a bit complex for a simple query, but let's do a basic version
    sent_ids = Current.user.sent_messages.select(:receiver_id).distinct.pluck(:receiver_id)
    received_ids = Current.user.received_messages.select(:sender_id).distinct.pluck(:sender_id)
    user_ids = (sent_ids + received_ids).uniq

    @users = User.where(id: user_ids).order(:id).paginate(pagination_params(default_per_page: DEFAULT_PER_PAGE))
    render json: @users.map { |u| { id: u.id, name: u.name, username: u.username } }
  end

  # GET /messages/:user_id
  # History with a specific user
  def show
    page_records = Message.between(Current.user.id, params[:id])
                          .order(created_at: :desc, id: :desc)
                          .paginate(pagination_params(default_per_page: DEFAULT_PER_PAGE))
                          .to_a

    # Mark only unread messages in the returned page as read
    unread_messages = page_records.select { |m| m.receiver_id == Current.user.id && m.read_at.nil? }
    if unread_messages.any?
      now = Time.current
      Message.where(id: unread_messages.map(&:id)).update_all(read_at: now)
      unread_messages.each { |m| m.read_at = now }
    end

    render json: page_records.reverse
  end

  # POST /messages
  def create
    @message = Current.user.sent_messages.build(message_params)
    if @message.save
      render json: @message, status: :created
    else
      render json: @message.errors, status: :unprocessable_content
    end
  end

  private

  def message_params
    params.require(:message).permit(:receiver_id, :content)
  end
end
