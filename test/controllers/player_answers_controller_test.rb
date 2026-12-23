require "test_helper"

class PlayerAnswersControllerTest < ActionDispatch::IntegrationTest
  fixtures :users # Changed from players
  fixtures :categories, :clinical_cases, :questions, :answers
   setup do
      @player_one = users(:player_one) # Changed from players(:player_one)
      @auth_headers = player_auth_headers(@player_one)
      @json_headers = { "Content-Type" => "application/json", "Accept" => "application/json" }
      clinical_cases(:one).update!(status: :published)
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
    assert_equal "parameter_missing", json_response["error_code"]
    assert_equal "Faltan datos requeridos en la solicitud.", json_response["error"]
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
    assert_equal "parameter_missing", json_response["error_code"]
    assert_equal "Faltan datos requeridos en la solicitud.", json_response["error"]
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

    assert_response :unprocessable_content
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

    assert_response :unprocessable_content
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

    assert_response :unprocessable_content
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

    assert_response :unprocessable_content
  end

  test "should roll back entire batch when a subsequent question has an unconfirmed answer key" do
    unconfirmed_question = Question.create!(
      text: "Unconfirmed question?",
      clinical_case: clinical_cases(:one),
      needs_review: true
    )
    unconfirmed_answer = Answer.create!(question: unconfirmed_question, text: "Option A", is_correct: false)

    mixed_payload = {
      user_answers: [
        { question_id: @question_one.id, answer_id: @answer_one.id },
        { question_id: unconfirmed_question.id, answer_id: unconfirmed_answer.id }
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: mixed_payload, headers: headers_with_auth
    end

    assert_response :unprocessable_content
    json_response = JSON.parse(response.body)
    assert_includes json_response["errors"].join(" "), "no tiene una clave de respuestas confirmada"
  end

  test "should reject player practice submission for pending clinical case question" do
    pending_case = ClinicalCase.create!(
      name: "Pending Case",
      description: "Pending description",
      category: categories(:one),
      status: :pending,
      user: @player_one
    )
    pending_question = Question.create!(text: "Pending Q?", clinical_case: pending_case)
    pending_answer = Answer.create!(question: pending_question, text: "Correct", is_correct: true)

    payload = {
      user_answers: [
        { question_id: pending_question.id, answer_id: pending_answer.id }
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: payload, headers: headers_with_auth
    end

    assert_response :unprocessable_content
    json_response = JSON.parse(response.body)
    assert_not_empty json_response["errors"]
  end

  test "should reject player practice submission for rejected clinical case question" do
    rejected_case = ClinicalCase.create!(
      name: "Rejected Case",
      description: "Rejected description",
      category: categories(:one),
      status: :rejected,
      rejection_reason: "Incomplete clinical details"
    )
    rejected_question = Question.create!(text: "Rejected Q?", clinical_case: rejected_case)
    rejected_answer = Answer.create!(question: rejected_question, text: "Correct", is_correct: true)

    payload = {
      user_answers: [
        { question_id: rejected_question.id, answer_id: rejected_answer.id }
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: payload, headers: headers_with_auth
    end

    assert_response :unprocessable_content
    json_response = JSON.parse(response.body)
    assert_not_empty json_response["errors"]
  end

  test "should allow player practice submission for published clinical case and standalone questions" do
    published_case = ClinicalCase.create!(
      name: "Published Case",
      description: "Published description",
      category: categories(:one),
      status: :published
    )
    published_question = Question.create!(text: "Published Q?", clinical_case: published_case)
    published_answer = Answer.create!(question: published_question, text: "Correct", is_correct: true)

    standalone_question = Question.create!(text: "Standalone Q?", category: categories(:one))
    standalone_answer = Answer.create!(question: standalone_question, text: "Correct", is_correct: true)

    payload = {
      user_answers: [
        { question_id: published_question.id, answer_id: published_answer.id },
        { question_id: standalone_question.id, answer_id: standalone_answer.id }
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_difference "UserAnswer.count", 2 do
      post player_answers_url, params: payload, headers: headers_with_auth
    end

    assert_response :created
  end

  test "should roll back entire batch when a subsequent question belongs to an unpublished clinical case" do
    pending_case = ClinicalCase.create!(
      name: "Mixed Pending Case",
      description: "Pending description",
      category: categories(:one),
      status: :pending
    )
    pending_question = Question.create!(text: "Mixed Pending Q?", clinical_case: pending_case)
    pending_answer = Answer.create!(question: pending_question, text: "Correct", is_correct: true)

    mixed_payload = {
      user_answers: [
        { question_id: @question_one.id, answer_id: @answer_one.id },
        { question_id: pending_question.id, answer_id: pending_answer.id }
      ]
    }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: mixed_payload, headers: headers_with_auth
    end

    assert_response :unprocessable_content
  end

  test "should enforce MAX_BATCH_SIZE before processing individual entries" do
    oversized_malformed = Array.new(UserAnswersController::MAX_BATCH_SIZE + 1, "not_an_object")
    payload = { user_answers: oversized_malformed }.to_json

    headers_with_auth = @auth_headers.merge(@json_headers)

    assert_no_changes "UserAnswer.count" do
      post player_answers_url, params: payload, headers: headers_with_auth
    end

    assert_response :unprocessable_content
    json_response = JSON.parse(response.body)
    assert_includes json_response["errors"].join(" "), UserAnswersController::MAX_BATCH_SIZE.to_s
  end

  test "should reject duplicate question_id entries with alternate ID representations" do
    headers_with_auth = @auth_headers.merge(@json_headers)
    alternate_representations = [
      @question_one.id.to_s,
      "0#{@question_one.id}",
      " #{@question_one.id} ",
      "+#{@question_one.id}"
    ]

    alternate_representations.each do |alt_id|
      payload = {
        user_answers: [
          { question_id: @question_one.id, answer_id: @answer_one.id },
          { question_id: alt_id, answer_id: @answer_one.id }
        ]
      }.to_json

      assert_no_changes "UserAnswer.count" do
        post player_answers_url, params: payload, headers: headers_with_auth
      end

      assert_response :unprocessable_content, "Expected 422 for alternate duplicate question_id #{alt_id.inspect}"
    end
  end
end
