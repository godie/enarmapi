require "test_helper"

class PlayerAnswersControllerTest < ActionDispatch::IntegrationTest
  fixtures :users # Changed from players
  fixtures :categories, :clinical_cases, :questions, :answers
   setup do
      @player_one = users(:player_one) # Changed from players(:player_one)
      @auth_headers = player_auth_headers(@player_one)
      @json_headers = { "Content-Type" => "application/json", "Accept" => "application/json" }
      @question_one = questions(:one)
      @question_two = questions(:two)
      @answer_one  = answers(:one)
      @answer_three  = answers(:three)
   end
  test "should get unauthorized on index without token" do
    get player_answers_url
    assert_response :unauthorized
  end

  test "should get index with valid token" do
    # Assuming you have some user_answers fixtures for @player_one
    # If not, you might need to create them programmatically in setup or within the test
    get player_answers_url, headers: @auth_headers
    assert_response :success
  end

  test "should create new user answer records with valid parameters and token" do
    valid_payload = {
      user_answers: [ # Changed from player_answers to user_answers
        { question_id: @question_one.id, answer_id: @answer_one.id },
        { question_id: @question_two.id, answer_id: @answer_three.id }
      ]
    }.to_json

    # Combine auth headers with JSON headers
    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_changes "UserAnswer.count", from: UserAnswer.count, to: UserAnswer.count + 2 do
      post player_answers_url, params: valid_payload, headers: headers_with_auth
    end

    assert_response :created # 201 Created
    json_response = JSON.parse(response.body)
    assert json_response["message"].start_with?("Respuestas guardadas correctamente!"),
      "Expected message to start with base text, got: #{json_response['message']}"

    # Verify that the answers are associated with the current user
    assert @player_one.user_answers.exists?(question_id: @question_one.id, answer_id: @answer_one.id)
    assert @player_one.user_answers.exists?(question_id: @question_two.id, answer_id: @answer_three.id)
  end

  test "should not create user answer records with invalid parameters and token" do
    invalid_payload = {
      user_answers: [ # Changed from player_answers to user_answers
        { question_id: 1, answer_id: 3 },
        { answer_id: 4 } # Missing question_id, assuming validation
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    # Note: `assert_no_changes` is important here as nothing should be saved
    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: invalid_payload, headers: headers_with_auth, as: :json
    end

    # Controller returns 400 Bad Request for missing params, not 422
    assert_response :bad_request # Changed from :unprocessable_entity
    json_response = JSON.parse(response.body)
    assert_includes json_response["error"], "param is missing or the value is empty or invalid: user_answers"
  end

  test "should not create user answer records without token" do
    valid_payload = {
      user_answers: [ # Changed from player_answers to user_answers
        { question_id: 1, answer_id: 3 }
      ]
    }.to_json

    # Send without authentication headers
    post player_answers_url, params: valid_payload, headers: @json_headers
    assert_response :unauthorized # Expect 401 Unauthorized
    # assert_no_changes "UserAnswer.count"
  end

  test "should return bad request if user_answers key is missing" do
    missing_key_payload = {
      some_other_key: "value"
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: missing_key_payload, headers: headers_with_auth
    end

    assert_response :bad_request # 400 Bad Request (ActionController::ParameterMissing)
  end

  test "should handle empty user_answers array gracefully" do
    empty_payload = { user_answers: [] }.to_json # Changed from player_answers to user_answers

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: empty_payload, headers: headers_with_auth
    end

    assert_response :bad_request # Or :ok if you prefer 200 for empty success
    json_response = JSON.parse(response.body)
    assert_equal "param is missing or the value is empty or invalid: user_answers", json_response["error"] # Changed from player_answers
  end

  test "should reject answer that does not belong to the specified question" do
    mismatched_payload = {
      user_answers: [
        { question_id: @question_one.id, answer_id: @answer_three.id }
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: mismatched_payload, headers: headers_with_auth
    end

    assert_response :unprocessable_entity
    json_response = JSON.parse(response.body)
    assert_includes json_response["errors"].join(" "), "does not belong to the specified question"
  end

  test "should reject batches exceeding MAX_BATCH_SIZE" do
    oversized_answers = (UserAnswersController::MAX_BATCH_SIZE + 1).times.map do |i|
      { question_id: i + 1, answer_id: @answer_one.id }
    end
    oversized_payload = { user_answers: oversized_answers }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: oversized_payload, headers: headers_with_auth
    end

    assert_response :unprocessable_entity
    json_response = JSON.parse(response.body)
    assert_includes json_response["errors"].join(" "), UserAnswersController::MAX_BATCH_SIZE.to_s
  end

  test "should reject duplicate question_id entries in the same batch" do
    duplicate_payload = {
      user_answers: [
        { question_id: @question_one.id, answer_id: @answer_one.id },
        { question_id: @question_one.id, answer_id: @answer_one.id }
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: duplicate_payload, headers: headers_with_auth
    end

    assert_response :unprocessable_entity
    json_response = JSON.parse(response.body)
    assert_not_empty json_response["errors"]
  end

  test "should roll back entire batch when a subsequent answer fails validation" do
    partial_invalid_payload = {
      user_answers: [
        { question_id: @question_one.id, answer_id: @answer_one.id },
        { question_id: @question_two.id, answer_id: @answer_one.id }
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: partial_invalid_payload, headers: headers_with_auth
    end

    assert_response :unprocessable_entity
  end
end
