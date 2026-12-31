class MessagesController < ApplicationController
  DEFAULT_PER_PAGE = 50

  before_action :authenticate_user!

  # Registrado DESPUES de authenticate_user!: Current.user ya esta cargado y
  # el limite se aplica por usuario autenticado.
  rate_limit to: 30, within: 1.minute, only: :create, name: "create_message",
    store: RATE_LIMIT_STORE_PROXY, by: -> { Current.user&.id }, with: RATE_LIMIT_RESPONSE

  # GET /messages/unread_summary es un endpoint de polling ligero (contador de no
  # leídos). Límite por usuario autenticado sobre el store compartido para contener
  # la carga de sondeo frecuente sin bloquear a otros usuarios.
  UNREAD_SUMMARY_RATE_LIMIT = 60
  UNREAD_SUMMARY_WINDOW = 1.minute
  rate_limit to: UNREAD_SUMMARY_RATE_LIMIT, within: UNREAD_SUMMARY_WINDOW, only: :unread_summary,
    store: RATE_LIMIT_STORE_PROXY, by: -> { Current.user&.id }, with: RATE_LIMIT_RESPONSE

  # GET /messages
  # List recent conversations ordered by latest message recency
  def index
    pagination = pagination_params(default_per_page: DEFAULT_PER_PAGE)
    per_page = pagination[:per_page]
    offset = (pagination[:page] - 1) * per_page
    current_id = Current.user.id

    ranked_subquery = Message.sanitize_sql_array([
      <<~SQL.squish,
        (
          SELECT
            messages.id,
            CASE WHEN messages.sender_id = ? THEN messages.receiver_id ELSE messages.sender_id END AS peer_id,
            messages.content,
            messages.created_at,
            ROW_NUMBER() OVER (
              PARTITION BY CASE WHEN messages.sender_id = ? THEN messages.receiver_id ELSE messages.sender_id END
              ORDER BY messages.created_at DESC, messages.id DESC
            ) AS rn
          FROM messages
          INNER JOIN users
            ON users.id = CASE WHEN messages.sender_id = ? THEN messages.receiver_id ELSE messages.sender_id END
          WHERE messages.sender_id = ? OR messages.receiver_id = ?
        ) AS ranked
      SQL
      current_id, current_id, current_id, current_id, current_id
    ])

    latest_messages = Message.unscoped
                             .from(ranked_subquery)
                             .select("ranked.id, ranked.peer_id, ranked.content, ranked.created_at")
                             .where("ranked.rn = 1")
                             .order(Arel.sql("ranked.created_at DESC, ranked.id DESC"))
                             .limit(per_page)
                             .offset(offset)
                             .to_a

    if latest_messages.empty?
      render json: []
      return
    end

    page_user_ids = latest_messages.map { |m| m[:peer_id].to_i }
    users_by_id = User.where(id: page_user_ids).index_by(&:id)
    ordered_users = page_user_ids.filter_map { |id| users_by_id[id] }
    last_message_by_peer = latest_messages.index_by { |m| m[:peer_id].to_i }

    unread_counts = Message.where(receiver_id: current_id, sender_id: page_user_ids, read_at: nil)
                           .group(:sender_id)
                           .count
    specialties_by_user_id = User.specialty_names_for(ordered_users)

    render json: ordered_users.map { |u|
      last_msg = last_message_by_peer[u.id]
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

  # GET /messages/unread_summary
  # Lightweight unread counts for navigation badge and dashboard cue
  def unread_summary
    total_unread, unread_conversations_count, latest_message_at =
      Message.where(receiver_id: Current.user.id, read_at: nil)
             .pick(
               Arel.sql("COUNT(*)"),
               Arel.sql("COUNT(DISTINCT sender_id)"),
               Arel.sql("MAX(created_at)")
             )

    render json: {
      total_unread: total_unread.to_i,
      unread_conversations_count: unread_conversations_count.to_i,
      latest_message_at: latest_message_at.respond_to?(:iso8601) ? latest_message_at.iso8601 : latest_message_at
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
