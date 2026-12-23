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
    page_user_ids = @users.map(&:id)

    if page_user_ids.empty?
      render json: []
      return
    end

    unread_counts = Message.where(receiver_id: Current.user.id, sender_id: page_user_ids, read_at: nil)
                           .group(:sender_id)
                           .count
    sent_max = Message.where(sender_id: Current.user.id, receiver_id: page_user_ids)
                      .group(:receiver_id)
                      .maximum(:id)
    received_max = Message.where(receiver_id: Current.user.id, sender_id: page_user_ids)
                          .group(:sender_id)
                          .maximum(:id)
    candidate_ids = (sent_max.values + received_max.values).compact.uniq
    candidate_messages = Message.where(id: candidate_ids).index_by(&:id)
    specialties_by_user_id = User.specialty_names_for(@users)

    render json: @users.map { |u|
      last_msg = [ candidate_messages[sent_max[u.id]], candidate_messages[received_max[u.id]] ]
                   .compact
                   .max_by { |m| [ m.created_at, m.id ] }
      preferences = u.preferences_hash
      {
        id: u.id,
        name: u.name,
        username: u.username,
        specialty: specialties_by_user_id[u.id],
        avatar: preferences["avatar"],
        last_message: last_msg&.content,
        last_message_time: last_msg&.created_at,
        unread_count: unread_counts[u.id] || 0
      }
    }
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
