require "test_helper"

class MessagesControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @user = users(:user_one)
    @other_user = users(:user_two)
    @auth_headers = admin_auth_headers(@user)
  end

  test "should get index when authenticated" do
    get messages_url, headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
  end

  test "index does not expose password_digest" do
    get messages_url, headers: @auth_headers, as: :json
    assert_response :success

    JSON.parse(response.body).each do |user|
      assert_not user.key?("password_digest"), "GET /messages leaked password_digest"
    end
  end

  test "should get unauthorized on index without token" do
    get messages_url, as: :json
    assert_response :unauthorized
  end

  test "should get show (conversation with user) when authenticated" do
    get message_url(@other_user), headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_kind_of Array, json
  end

  test "should create message when authenticated" do
    assert_difference("Message.count", 1) do
      post messages_url,
        params: { message: { receiver_id: @other_user.id, content: "Hello!" } },
        headers: @auth_headers,
        as: :json
    end
    assert_response :created
    json = JSON.parse(response.body)
    assert_equal "Hello!", json["content"]
    assert_equal @other_user.id, json["receiver_id"]
  end

  test "should not create message with invalid params" do
    assert_no_difference("Message.count") do
      post messages_url,
        params: { message: { receiver_id: @other_user.id, content: "" } },
        headers: @auth_headers,
        as: :json
    end
    assert_response :unprocessable_content
  end

  test "should allow message at maximum content length" do
    content = "a" * Message::MAX_CONTENT_LENGTH
    assert_difference("Message.count", 1) do
      post messages_url,
        params: { message: { receiver_id: @other_user.id, content: content } },
        headers: @auth_headers,
        as: :json
    end
    assert_response :created
    json = JSON.parse(response.body)
    assert_equal Message::MAX_CONTENT_LENGTH, json["content"].length
  end

  test "should reject oversized message content with 422" do
    oversized_content = "a" * (Message::MAX_CONTENT_LENGTH + 1)
    assert_no_difference("Message.count") do
      post messages_url,
        params: { message: { receiver_id: @other_user.id, content: oversized_content } },
        headers: @auth_headers,
        as: :json
    end
    assert_response :unprocessable_content
    json = JSON.parse(response.body)
    assert json.key?("content"), "Expected validation error on content"
  end

  test "create enforces per-user rate limit and returns 429 with Retry-After" do
    store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = store
    other_headers = admin_auth_headers(@other_user)
    shared_ip = { "REMOTE_ADDR" => "203.0.113.77" }

    begin
      30.times do |i|
        post messages_url,
          params: { message: { receiver_id: @other_user.id, content: "Message #{i}" } },
          headers: @auth_headers.merge(shared_ip),
          as: :json
        assert_response :created
      end

      assert_no_difference("Message.count") do
        post messages_url,
          params: { message: { receiver_id: @other_user.id, content: "Rate limited" } },
          headers: @auth_headers.merge(shared_ip),
          as: :json
      end
      assert_response :too_many_requests
      assert_equal "60", response.headers["Retry-After"]

      # Another authenticated user behind the same IP is not throttled
      assert_difference("Message.count", 1) do
        post messages_url,
          params: { message: { receiver_id: @user.id, content: "Other user message" } },
          headers: other_headers.merge(shared_ip),
          as: :json
      end
      assert_response :created

      # Limit resets after the 1-minute window expires
      travel 61.seconds do
        assert_difference("Message.count", 1) do
          post messages_url,
            params: { message: { receiver_id: @other_user.id, content: "After window" } },
            headers: @auth_headers.merge(shared_ip),
            as: :json
        end
        assert_response :created
      end
    ensure
      store.clear
      ApplicationController.rate_limit_store = nil
    end
  end

  test "show returns latest page by default in ascending order and paginates older messages" do
    base_time = 2.hours.ago
    created = 55.times.map do |i|
      Message.create!(
        sender: @other_user,
        receiver: @user,
        content: "msg-#{i + 1}",
        created_at: base_time + i.seconds
      )
    end

    # Default page returns the 50 most recent messages (msg-6..msg-55) in ascending order
    get message_url(@other_user), headers: @auth_headers
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal 50, json.length
    assert_equal "msg-6", json.first["content"]
    assert_equal "msg-55", json.last["content"]
    assert json.all? { |m| m["read_at"].present? }, "Expected returned unread messages to be marked read"

    # Older unreturned messages (msg-1..msg-5) remain unread until requested
    older_ids = created.first(5).map(&:id)
    assert_equal 5, Message.where(id: older_ids, read_at: nil).count

    # Page 2 returns the remaining 5 older messages in ascending order and marks them read
    get message_url(@other_user), params: { page: 2, per_page: 50 }, headers: @auth_headers
    assert_response :success
    page2 = JSON.parse(response.body)
    assert_equal 5, page2.length
    assert_equal %w[msg-1 msg-2 msg-3 msg-4 msg-5], page2.map { |m| m["content"] }
    assert_equal 0, Message.where(id: older_ids, read_at: nil).count
  end

  test "show caps per_page at MAX_PER_PAGE and handles malformed pagination params" do
    base_time = 3.hours.ago
    105.times do |i|
      Message.create!(
        sender: @user,
        receiver: @other_user,
        content: "bulk-#{i + 1}",
        created_at: base_time + i.seconds
      )
    end

    get message_url(@other_user), params: { per_page: 500 }, headers: @auth_headers
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal ApplicationController::MAX_PER_PAGE, json.length
    assert_equal "bulk-6", json.first["content"]
    assert_equal "bulk-105", json.last["content"]

    get message_url(@other_user), params: { page: "-3", per_page: "invalid" }, headers: @auth_headers
    assert_response :success
    fallback_json = JSON.parse(response.body)
    assert_equal MessagesController::DEFAULT_PER_PAGE, fallback_json.length
    assert_equal "bulk-56", fallback_json.first["content"]
    assert_equal "bulk-105", fallback_json.last["content"]
  end

  test "index paginates conversation contacts and preserves contact fields" do
    contacts = [ @other_user, users(:player_one), users(:player_two) ]
    contacts.each do |contact|
      Message.create!(sender: @user, receiver: contact, content: "Hi #{contact.name}")
    end

    get messages_url, params: { page: 1, per_page: 2 }, headers: @auth_headers
    assert_response :success
    page1 = JSON.parse(response.body)
    assert_equal 2, page1.length
    page1.each do |entry|
      assert_equal %w[avatar id last_message last_message_time name specialty unread_count username], entry.keys.sort
      assert_not entry.key?("email")
    end

    get messages_url, params: { page: 2, per_page: 2 }, headers: @auth_headers
    assert_response :success
    page2 = JSON.parse(response.body)
    assert_equal 1, page2.length
    assert_empty(page1.map { |u| u["id"] } & page2.map { |u| u["id"] })
  end

  test "index includes last_message, last_message_time, unread_count, and participant metadata" do
    @other_user.update!(preferences: { "specialty" => "Pediatría", "avatar" => "face" })
    older_time = 2.hours.ago.change(usec: 0)
    latest_time = 10.minutes.ago.change(usec: 0)

    Message.create!(sender: @user, receiver: @other_user, content: "Primer mensaje", created_at: older_time)
    Message.create!(sender: @other_user, receiver: @user, content: "No leído 1", read_at: nil, created_at: 30.minutes.ago)
    Message.create!(sender: @other_user, receiver: @user, content: "Último mensaje", read_at: nil, created_at: latest_time)

    get messages_url, headers: @auth_headers
    assert_response :success
    json = JSON.parse(response.body)
    entry = json.find { |u| u["id"] == @other_user.id }
    assert_not_nil entry
    assert_equal "Último mensaje", entry["last_message"]
    assert_equal latest_time.iso8601, Time.zone.parse(entry["last_message_time"]).iso8601
    assert_equal 2, entry["unread_count"]
    assert_equal "Pediatría", entry["specialty"]
    assert_equal "face", entry["avatar"]

    # Reading the conversation clears unread_count
    get message_url(@other_user), headers: @auth_headers
    assert_response :success

    get messages_url, headers: @auth_headers
    assert_response :success
    refreshed = JSON.parse(response.body).find { |u| u["id"] == @other_user.id }
    assert_equal 0, refreshed["unread_count"]
  end

  test "index resolves V2 specialties from preferences with a single batched Category query" do
    cat_priority = Category.create!(name: "Urgencias #{SecureRandom.hex(3)}")
    cat_first = Category.create!(name: "Ginecología #{SecureRandom.hex(3)}")

    @other_user.update!(preferences: { "priority_category_id" => cat_priority.id, "specialties" => [ cat_first.id ] })
    peer = users(:player_one)
    peer.update!(preferences: { "specialties" => [ cat_first.id ] })

    Message.create!(sender: @user, receiver: @other_user, content: "Hola 1")
    Message.create!(sender: @user, receiver: peer, content: "Hola 2")

    category_queries = 0
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
      next if payload[:name] == "SCHEMA"
      category_queries += 1 if payload[:sql].include?("`categories`")
    end

    begin
      get messages_url, headers: @auth_headers
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    assert_response :success
    assert_equal 1, category_queries, "Expected a single batched Category query in messages#index"

    json = JSON.parse(response.body)
    assert_equal cat_priority.name, json.find { |u| u["id"] == @other_user.id }["specialty"]
    assert_equal cat_first.name, json.find { |u| u["id"] == peer.id }["specialty"]
  end

  test "index orders conversations by latest message created_at desc and id desc before pagination" do
    older_peer = @other_user
    middle_peer = users(:player_one)
    newest_peer = users(:player_two)

    Message.create!(sender: @user, receiver: older_peer, content: "Viejo", created_at: 3.hours.ago)
    Message.create!(sender: middle_peer, receiver: @user, content: "Intermedio", created_at: 2.hours.ago)
    Message.create!(sender: @user, receiver: newest_peer, content: "Más reciente", created_at: 10.minutes.ago)

    # First page (per_page: 2) must contain newest_peer then middle_peer, regardless of user IDs
    get messages_url, params: { page: 1, per_page: 2 }, headers: @auth_headers
    assert_response :success
    page1 = JSON.parse(response.body)
    assert_equal [ newest_peer.id, middle_peer.id ], page1.map { |u| u["id"] }
    assert_equal "Más reciente", page1.first["last_message"]

    # Second page contains the oldest conversation
    get messages_url, params: { page: 2, per_page: 2 }, headers: @auth_headers
    assert_response :success
    page2 = JSON.parse(response.body)
    assert_equal [ older_peer.id ], page2.map { |u| u["id"] }

    # Sending a newer message to older_peer moves it to the top immediately
    Message.create!(sender: older_peer, receiver: @user, content: "Ahora soy el más reciente", created_at: 1.minute.ago)
    get messages_url, params: { page: 1, per_page: 3 }, headers: @auth_headers
    assert_response :success
    reordered = JSON.parse(response.body)
    assert_equal [ older_peer.id, newest_peer.id, middle_peer.id ], reordered.map { |u| u["id"] }
    assert_equal "Ahora soy el más reciente", reordered.first["last_message"]
  end

  test "index breaks equal timestamp ties by latest message id descending" do
    shared_time = 15.minutes.ago.change(usec: 0)
    first_peer = @other_user
    second_peer = users(:player_one)

    Message.create!(sender: @user, receiver: first_peer, content: "Empate 1", created_at: shared_time)
    Message.create!(sender: @user, receiver: second_peer, content: "Empate 2", created_at: shared_time)

    get messages_url, headers: @auth_headers
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal [ second_peer.id, first_peer.id ], json.first(2).map { |u| u["id"] }
  end

  test "unread_summary requires authentication" do
    get unread_summary_messages_url, as: :json
    assert_response :unauthorized
  end

  test "unread_summary returns zeros and nil latest_message_at when there are no unread messages" do
    Message.create!(sender: @user, receiver: @other_user, content: "Enviado por mi", read_at: nil)
    Message.create!(sender: @other_user, receiver: @user, content: "Ya leido", read_at: 5.minutes.ago)

    get unread_summary_messages_url, headers: @auth_headers, as: :json
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 0, json["total_unread"]
    assert_equal 0, json["unread_conversations_count"]
    assert_nil json["latest_message_at"]
  end

  test "unread_summary returns accurate totals across multiple peers and updates after reading" do
    second_peer = users(:player_one)
    earlier_time = 20.minutes.ago.change(usec: 0)
    latest_time = 2.minutes.ago.change(usec: 0)

    Message.create!(sender: @other_user, receiver: @user, content: "No leido 1", read_at: nil, created_at: earlier_time)
    Message.create!(sender: @other_user, receiver: @user, content: "No leido 2", read_at: nil, created_at: 10.minutes.ago.change(usec: 0))
    Message.create!(sender: second_peer, receiver: @user, content: "No leido otro", read_at: nil, created_at: latest_time)
    Message.create!(sender: second_peer, receiver: @user, content: "Ya leido", read_at: 1.hour.ago, created_at: 1.hour.ago)
    Message.create!(sender: @user, receiver: @other_user, content: "Propio", read_at: nil, created_at: 1.minute.ago)

    get unread_summary_messages_url, headers: @auth_headers, as: :json
    assert_response :success

    json = JSON.parse(response.body)
    assert_equal 3, json["total_unread"]
    assert_equal 2, json["unread_conversations_count"]
    assert_equal latest_time.iso8601, Time.zone.parse(json["latest_message_at"]).iso8601

    # Opening the conversation with @other_user marks those 2 messages as read
    get message_url(@other_user), headers: @auth_headers, as: :json
    assert_response :success

    get unread_summary_messages_url, headers: @auth_headers, as: :json
    assert_response :success

    refreshed = JSON.parse(response.body)
    assert_equal 1, refreshed["total_unread"]
    assert_equal 1, refreshed["unread_conversations_count"]
    assert_equal latest_time.iso8601, Time.zone.parse(refreshed["latest_message_at"]).iso8601
  end

  test "unread_summary enforces per-user rate limit and returns 429 with Retry-After" do
    store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = store
    limit = MessagesController::UNREAD_SUMMARY_RATE_LIMIT
    other_headers = admin_auth_headers(@other_user)

    begin
      limit.times do |i|
        get unread_summary_messages_url, headers: @auth_headers, as: :json
        assert_response :success, "Request #{i} should succeed before hitting the limit"
      end

      get unread_summary_messages_url, headers: @auth_headers, as: :json
      assert_response :too_many_requests
      assert_equal "60", response.headers["Retry-After"]

      # Otro usuario autenticado no es throttled por el límite del primero
      get unread_summary_messages_url, headers: other_headers, as: :json
      assert_response :success

      # Límite se reajusta tras la ventana
      travel 61.seconds do
        get unread_summary_messages_url, headers: @auth_headers, as: :json
        assert_response :success
      end
    ensure
      store.clear
      ApplicationController.rate_limit_store = nil
    end
  end
end
