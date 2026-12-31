require "test_helper"

class ClinicalCasesControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :categories, :clinical_cases, :questions, :answers

  setup do
    @admin_user = users(:admin) # From users.yml
    @auth_headers = admin_auth_headers(@admin_user)
    @category = categories(:one) # From categories.yml
    # Ensure clinical_cases(:one) exists and has associated questions and answers from fixtures
    # For simplicity, we'll use clinical_cases(:one) which should be defined in clinical_cases.yml
    # and have related questions in questions.yml, and answers in answers.yml linked back.
    @existing_clinical_case = clinical_cases(:one)


    @valid_clinical_case_attrs = {
      name: "New Case Title", # Changed from title
      description: "A description for the new case.",
      category_id: @category.id,
      questions_attributes: [
        {
          text: "What is the primary symptom for this new case?",
          # explanation: "This is important to know for diagnosis.", # Removed
          # points: 10, # Removed
          answers_attributes: [
            { text: "Symptom Answer A (Correct)", is_correct: true, description: "This is the correct primary symptom." },
            { text: "Symptom Answer B (Incorrect)", is_correct: false, description: "This is not the primary symptom." }
          ]
        }
      ]
    }

    @invalid_clinical_case_attrs = {
      name: "", # Invalid: name is blank, Changed from title
      description: "A description for an invalid case.",
      category_id: @category.id # Assuming category is valid
    }
  end

  # --- Authentication Tests ---
  test "should get unauthorized on index without token" do
    get clinical_cases_url, as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on show without token" do
    get clinical_case_url(@existing_clinical_case), as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on create without token" do
    post clinical_cases_url, params: { clinical_case: @valid_clinical_case_attrs }, as: :json
    assert_response :unauthorized
  end

  test "index does not 500 when page is a nested hash" do
    get "#{clinical_cases_url}?page[page]=1&page[q]=caso", headers: @auth_headers, as: :json
    assert_response :success
    json = JSON.parse(response.body)
    assert_equal 1, json["current_page"]
  end

  test "index accepts per_page with a cap" do
    get "#{clinical_cases_url}?per_page=1000", headers: @auth_headers, as: :json
    assert_response :success
    assert_operator JSON.parse(response.body)["per_page"], :<=, 100
  end

  test "index falls back to page 1 for a non-numeric page" do
    get "#{clinical_cases_url}?page=abc", headers: @auth_headers, as: :json
    assert_response :success
    assert_equal 1, JSON.parse(response.body)["current_page"]
  end

  test "should get unauthorized on update without token" do
    put clinical_case_url(@existing_clinical_case), params: { clinical_case: { name: "Updated Title Attempt" } }, as: :json # Changed from title
    assert_response :unauthorized
  end

  test "should get unauthorized on destroy without token" do
    delete clinical_case_url(@existing_clinical_case), as: :json
    assert_response :unauthorized
  end

  # --- CRUD Tests (as Admin) ---
  test "should get index of clinical_cases when authenticated" do
    get clinical_cases_url, headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_not_empty response_json["clinical_cases"], "Response should contain clinical cases"
  end

  test "should get clinical_cases for category via nested route" do
    get category_clinical_cases_url(@category), headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert response_json.key?("clinical_cases")
    assert_kind_of Array, response_json["clinical_cases"]
  end

  test "should create clinical_case with nested attributes when authenticated" do
    assert_difference("ClinicalCase.count", 1) do
      assert_difference("Question.count", @valid_clinical_case_attrs[:questions_attributes].size) do
        # Assuming the first question has 2 answers as defined in @valid_clinical_case_attrs
        num_answers_in_first_question = @valid_clinical_case_attrs[:questions_attributes][0][:answers_attributes].size
        assert_difference("Answer.count", num_answers_in_first_question) do
          post clinical_cases_url, params: { clinical_case: @valid_clinical_case_attrs }, headers: @auth_headers, as: :json
        end
      end
    end
    assert_response :created
    response_json = JSON.parse(response.body)
    assert_equal @valid_clinical_case_attrs[:name], response_json["name"] # Changed from title
    assert_equal @valid_clinical_case_attrs[:questions_attributes].size, response_json["questions"].size, "Should create the correct number of questions"
    assert_equal @valid_clinical_case_attrs[:questions_attributes][0][:answers_attributes].size, response_json["questions"][0]["answers"].size, "Should create the correct number of answers for the first question"
  end

  test "should show clinical_case with questions and answers when authenticated" do
    get clinical_case_url(@existing_clinical_case), headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_equal @existing_clinical_case.name, response_json["name"] # Changed from title
    assert_not_nil response_json["questions"], "Should include questions"
    # Check if the first question has answers, if questions exist
    if response_json["questions"]&.first
      assert_not_nil response_json["questions"][0]["answers"], "Should include answers for questions if questions exist"
    end
  end

  test "should update clinical_case (title and add a question) when authenticated" do
    updated_title = "Updated Case Title Special"

    # It's important that question_id for existing questions is not provided unless updating that specific question.
    # For adding new questions, no 'id' should be present in the attributes hash.
    update_params = {
      name: updated_title, # Changed from title
      questions_attributes: [
        # This represents adding a new question
        {
          text: "A brand new question for update?",
          # explanation: "New explanation for update.", # Removed
          # points: 5, # Removed
          answers_attributes: [
            { text: "New Answer A for update (Correct)", is_correct: true }
          ]
        }
      ]
    }

    initial_question_count = @existing_clinical_case.questions.count
    initial_answer_count = @existing_clinical_case.questions.sum { |q| q.answers.count }

    new_question_answer_count = update_params[:questions_attributes][0][:answers_attributes].size

    assert_difference("Question.count", 1, "A new question should be added") do
      assert_difference("Answer.count", new_question_answer_count, "Answers for the new question should be added") do
        put clinical_case_url(@existing_clinical_case), params: { clinical_case: update_params }, headers: @auth_headers, as: :json
      end
    end

    assert_response :success
    @existing_clinical_case.reload

    assert_equal updated_title, @existing_clinical_case.name # Changed from title
    assert_equal initial_question_count + 1, @existing_clinical_case.questions.count, "Question count should increment by 1"
    assert @existing_clinical_case.questions.any? { |q| q.text == "A brand new question for update?" }
  end

  test "should correctly handle _destroy for nested questions on update" do
    # Ensure the clinical case has at least one question to destroy
    # Create a specific case with a question for this test to avoid fixture side effects
    test_case = ClinicalCase.create!(name: "Case for destroying question", category: @category, description: "Test") # Changed from title
    question_to_destroy = test_case.questions.create!(text: "To be destroyed") # Removed points

    assert_not_nil question_to_destroy, "Test setup failed: question to destroy is nil"

    assert_difference("Question.count", -1) do
      put clinical_case_url(test_case), params: {
        clinical_case: {
          questions_attributes: [
            { id: question_to_destroy.id, _destroy: "1" } # Use '1' or true for _destroy
          ]
        }
      }, headers: @auth_headers, as: :json
    end
    assert_response :success
    assert_not Question.exists?(question_to_destroy.id), "Question should be destroyed"
  end

  # --- Imagen del caso: subida (admin y autor) + image_url en el show ---
  test "case owner can upload an image to their own case" do
    owner = users(:user_one)
    cc = ClinicalCase.create!(name: "MioConImagen", category: @category, status: :pending, user_id: owner.id)
    png = fixture_file_upload("test/fixtures/files/sample.png", "image/png")

    post "/clinical_cases/#{cc.id}/image", params: { image: png }, headers: admin_auth_headers(owner)

    assert_response :success
    assert cc.reload.image.attached?, "image must be attached"
  end

  test "admin can upload an image to any case" do
    cc = ClinicalCase.create!(name: "AdminImg", category: @category, status: :published)
    png = fixture_file_upload("test/fixtures/files/sample.png", "image/png")

    post "/clinical_cases/#{cc.id}/image", params: { image: png }, headers: @auth_headers
    assert_response :success
    assert cc.reload.image.attached?
  end

  test "a non-owner cannot upload an image to someone else's case" do
    other_owner = users(:user_two)
    cc = ClinicalCase.create!(name: "Ajena", category: @category, status: :published, user_id: other_owner.id)
    intruder = users(:user_one)
    png = fixture_file_upload("test/fixtures/files/sample.png", "image/png")

    post "/clinical_cases/#{cc.id}/image", params: { image: png }, headers: admin_auth_headers(intruder)
    assert_response :forbidden
    assert_not cc.reload.image.attached?
  end

  test "a non-owner cannot upload an image to someone else's pending case" do
    other_owner = users(:user_two)
    cc = ClinicalCase.create!(name: "AjenaPendiente", category: @category, status: :pending, user_id: other_owner.id)
    intruder = users(:user_one)
    png = fixture_file_upload("test/fixtures/files/sample.png", "image/png")

    post "/clinical_cases/#{cc.id}/image", params: { image: png }, headers: admin_auth_headers(intruder)

    assert_response :forbidden
    assert_equal "No autorizado", JSON.parse(response.body)["error"]
    assert_not cc.reload.image.attached?
  end

  test "rejects owner upload when case is published concurrently before locked save" do
    owner = users(:user_one)
    cc = ClinicalCase.create!(name: "ModeradoConcurrente", category: @category, status: :pending, user_id: owner.id)
    question = Question.create!(text: "Q?", clinical_case: cc)
    question.answers.create!(text: "A", is_correct: true)
    cc.image.attach(
      io: StringIO.new(File.binread(Rails.root.join("test/fixtures/files/sample.png"))),
      filename: "original.png",
      content_type: "image/png"
    )
    original_blob_id = cc.reload.image.blob_id

    stale_case = ClinicalCase.find(cc.id)
    assert stale_case.pending?

    put clinical_case_url(cc), params: { clinical_case: { status: "published" } }, headers: @auth_headers, as: :json
    assert_response :success
    assert cc.reload.published?

    ClinicalCase.stubs(:find).with(cc.id.to_s).returns(stale_case)
    png = fixture_file_upload("test/fixtures/files/sample.png", "image/png")

    post "/clinical_cases/#{cc.id}/image", params: { image: png }, headers: admin_auth_headers(owner)

    assert_response :forbidden
    assert_equal "No autorizado", JSON.parse(response.body)["error"]
    cc.reload
    assert cc.published?
    assert cc.image.attached?, "existing image must remain attached"
    assert_equal original_blob_id, cc.image.blob_id, "concurrent upload must not replace existing image"
  end

  test "malformed image parameter returns 422 without removing existing valid image" do
    owner = users(:user_one)
    cc = ClinicalCase.create!(name: "MalformedImageParam", category: @category, status: :pending, user_id: owner.id)
    cc.image.attach(
      io: StringIO.new(File.binread(Rails.root.join("test/fixtures/files/sample.png"))),
      filename: "original.png",
      content_type: "image/png"
    )
    original_blob_id = cc.reload.image.blob_id

    post "/clinical_cases/#{cc.id}/image", params: { image: "not-a-file" }, headers: admin_auth_headers(owner)

    assert_response :unprocessable_content
    assert_includes JSON.parse(response.body)["errors"], "Image debe ser PNG o JPG"
    cc.reload
    assert cc.image.attached?, "existing valid image must remain attached"
    assert_equal original_blob_id, cc.image.blob_id
  end

  test "case owner cannot upload an image to their own published case" do
    owner = users(:user_one)
    cc = ClinicalCase.create!(name: "PublicadoPropio", category: @category, status: :published, user_id: owner.id)
    cc.image.attach(
      io: StringIO.new(File.binread(Rails.root.join("test/fixtures/files/sample.png"))),
      filename: "original.png",
      content_type: "image/png"
    )
    original_blob_id = cc.reload.image.blob_id
    png = fixture_file_upload("test/fixtures/files/sample.png", "image/png")

    post "/clinical_cases/#{cc.id}/image", params: { image: png }, headers: admin_auth_headers(owner)

    assert_response :forbidden
    assert_equal "No autorizado", JSON.parse(response.body)["error"]
    cc.reload
    assert cc.image.attached?, "existing image must remain attached"
    assert_equal original_blob_id, cc.image.blob_id, "existing image must not be replaced"
  end

  test "case owner cannot upload an image to their own rejected case" do
    owner = users(:user_one)
    cc = ClinicalCase.create!(
      name: "RechazadoPropio",
      category: @category,
      status: :rejected,
      rejection_reason: "Falta informacion",
      user_id: owner.id
    )
    png = fixture_file_upload("test/fixtures/files/sample.png", "image/png")

    post "/clinical_cases/#{cc.id}/image", params: { image: png }, headers: admin_auth_headers(owner)

    assert_response :forbidden
    assert_equal "No autorizado", JSON.parse(response.body)["error"]
    assert_not cc.reload.image.attached?
  end

  test "upload returns bad request when image param is blank" do
    cc = ClinicalCase.create!(name: "SinImagen", category: @category, status: :published)

    post "/clinical_cases/#{cc.id}/image", params: {}, headers: @auth_headers

    assert_response :bad_request
    assert_equal "Imagen requerida", JSON.parse(response.body)["error"]
  end

  test "invalid replacement upload returns 422 without removing existing valid image" do
    owner = users(:user_one)
    cc = ClinicalCase.create!(name: "ConImagenValida", category: @category, status: :pending, user_id: owner.id)
    cc.image.attach(
      io: StringIO.new(File.binread(Rails.root.join("test/fixtures/files/sample.png"))),
      filename: "original.png",
      content_type: "image/png"
    )
    original_blob_id = cc.reload.image.blob_id
    svg = fixture_file_upload("test/fixtures/files/sample.svg", "image/svg+xml")

    post "/clinical_cases/#{cc.id}/image", params: { image: svg }, headers: admin_auth_headers(owner)

    assert_response :unprocessable_content
    cc.reload
    assert cc.image.attached?, "existing valid image must not be purged on invalid replacement"
    assert_equal original_blob_id, cc.image.blob_id
  end

  test "upload rejects spoofed png extension with non-image content without removing existing image" do
    cc = ClinicalCase.create!(name: "SpoofedPng", category: @category, status: :published)
    cc.image.attach(
      io: StringIO.new(File.binread(Rails.root.join("test/fixtures/files/sample.png"))),
      filename: "original.png",
      content_type: "image/png"
    )
    original_blob_id = cc.reload.image.blob_id
    spoofed = Rack::Test::UploadedFile.new(
      Rails.root.join("test/fixtures/files/sample.svg"),
      "image/png",
      original_filename: "evil.png"
    )

    post "/clinical_cases/#{cc.id}/image", params: { image: spoofed }, headers: @auth_headers

    assert_response :unprocessable_content
    cc.reload
    assert cc.image.attached?, "existing valid image must remain attached"
    assert_equal original_blob_id, cc.image.blob_id
  end

  test "oversized replacement upload returns 422 without removing existing valid image" do
    cc = ClinicalCase.create!(name: "BigReplacement", category: @category, status: :published)
    cc.image.attach(
      io: StringIO.new(File.binread(Rails.root.join("test/fixtures/files/sample.png"))),
      filename: "original.png",
      content_type: "image/png"
    )
    original_blob_id = cc.reload.image.blob_id

    file = Tempfile.new([ "big", ".png" ])
    file.binmode
    file.write(File.binread(Rails.root.join("test/fixtures/files/sample.png")))
    file.write("a" * (5.megabytes + 1))
    file.rewind
    big = Rack::Test::UploadedFile.new(file.path, "image/png", original_filename: "big.png")

    post "/clinical_cases/#{cc.id}/image", params: { image: big }, headers: @auth_headers

    assert_response :unprocessable_content
    cc.reload
    assert cc.image.attached?, "existing valid image must remain attached"
    assert_equal original_blob_id, cc.image.blob_id
  ensure
    file&.close!
  end

  test "upload rejects a non-image file" do
    cc = ClinicalCase.create!(name: "MalUpload", category: @category, status: :published)
    gif = fixture_file_upload("test/fixtures/files/sample.gif", "image/gif")

    post "/clinical_cases/#{cc.id}/image", params: { image: gif }, headers: @auth_headers
    assert_response :unprocessable_content
    assert_not cc.reload.image.attached?
  end

  test "upload rejects svg (vector XSS when served inline)" do
    cc = ClinicalCase.create!(name: "SvgUpload", category: @category, status: :published)
    svg = fixture_file_upload("test/fixtures/files/sample.svg", "image/svg+xml")

    post "/clinical_cases/#{cc.id}/image", params: { image: svg }, headers: @auth_headers
    assert_response :unprocessable_content
    assert_not cc.reload.image.attached?
  end

  test "upload rejects an image larger than 5 MB" do
    cc = ClinicalCase.create!(name: "BigUpload", category: @category, status: :published)
    file = Tempfile.new([ "big", ".png" ])
    file.binmode
    file.write("a" * (5.megabytes + 1))
    file.rewind
    big = Rack::Test::UploadedFile.new(file.path, "image/png", original_filename: "big.png")

    post "/clinical_cases/#{cc.id}/image", params: { image: big }, headers: @auth_headers
    assert_response :unprocessable_content
    assert_not cc.reload.image.attached?
  ensure
    file&.close!
  end

  test "show includes image_url when the case has an image" do
    cc = ClinicalCase.create!(name: "ConUrl", category: @category, status: :published)
    cc.image.attach(io: StringIO.new("PNGDATA"), filename: "i.png", content_type: "image/png")

    get clinical_case_url(cc), headers: @auth_headers, as: :json
    assert_response :success
    assert_match %r{/rails/active_storage/}, JSON.parse(response.body)["image_url"].to_s
  end

  test "show returns image_url null when the case has no image" do
    cc = ClinicalCase.create!(name: "SinUrl", category: @category, status: :published)

    get clinical_case_url(cc), headers: @auth_headers, as: :json
    assert_response :success
    assert_nil JSON.parse(response.body)["image_url"]
  end

  # --- Nested attributes: borrar/cambiar sin duplicar ni dejar huerfanos ---
  test "nested answers: _destroy removes an answer and is_correct changes" do
    cc = ClinicalCase.create!(name: "Nested", category: @category, status: :published)
    q = cc.questions.create!(text: "p")
    keep = q.answers.create!(text: "keep", is_correct: false)
    drop = q.answers.create!(text: "drop", is_correct: true)

    assert_difference("Answer.count", -1) do
      put clinical_case_url(cc), params: { clinical_case: {
        questions_attributes: [ {
          id: q.id,
          answers_attributes: [ { id: keep.id, is_correct: true }, { id: drop.id, _destroy: true } ]
        } ]
      } }, headers: @auth_headers, as: :json
    end

    assert_response :success
    assert keep.reload.is_correct, "is_correct must change"
    assert_not Answer.exists?(drop.id), "answer must be destroyed"
  end

  test "nested answers: string _destroy values are honored" do
    cc = ClinicalCase.create!(name: "NestedStr", category: @category, status: :published)
    q = cc.questions.create!(text: "p")
    kept = q.answers.create!(text: "kept", is_correct: true)
    killed = q.answers.create!(text: "killed", is_correct: false)

    put clinical_case_url(cc), params: { clinical_case: {
      questions_attributes: [ { id: q.id, answers_attributes: [
        { id: kept.id, _destroy: "false" },
        { id: killed.id, _destroy: "1" }
      ] } ]
    } }, headers: @auth_headers, as: :json

    assert_response :success
    assert Answer.exists?(kept.id), "_destroy false must keep the answer"
    assert_not Answer.exists?(killed.id), "_destroy '1' must destroy the answer"
  end

  test "editing a case does not duplicate questions or orphan answers" do
    cc = ClinicalCase.create!(name: "Dup", category: @category, status: :published)
    q = cc.questions.create!(text: "p")
    q.answers.create!(text: "a1", is_correct: true)
    q.answers.create!(text: "a2", is_correct: false)

    assert_no_difference([ "Question.count", "Answer.count" ]) do
      put clinical_case_url(cc), params: { clinical_case: {
        questions_attributes: [ { id: q.id, text: "p-edit" } ]
      } }, headers: @auth_headers, as: :json
    end

    assert_response :success
    cc.reload
    assert_equal 1, cc.questions.count
    assert_equal 2, cc.questions.first.answers.count, "answers must not be lost"
    assert_equal 0, Question.where(clinical_case_id: nil).count, "no orphan questions"
  end

  test "nested attributes cannot touch another case's question" do
    mine = ClinicalCase.create!(name: "Mine", category: @category, status: :published)
    other = ClinicalCase.create!(name: "Other", category: @category, status: :published)
    foreign = other.questions.create!(text: "ajena")

    put clinical_case_url(mine), params: { clinical_case: {
      questions_attributes: [ { id: foreign.id, _destroy: true } ]
    } }, headers: @auth_headers, as: :json

    assert_response :not_found
    assert Question.exists?(foreign.id), "another case's question must not be touched"
  end

  test "should destroy clinical_case when authenticated" do
    # Create a new case to destroy to avoid fixture dependency issues
    case_to_destroy = ClinicalCase.create!(name: "To Be Deleted Case", description: "Delete me please", category: @category) # Changed from title
    assert_difference("ClinicalCase.count", -1) do
      delete clinical_case_url(case_to_destroy), headers: @auth_headers, as: :json
    end
    assert_response :no_content
  end

  # --- Moderacion: autor visible + rejection_reason obligatorio (#190) ---
  test "index exposes the author of each case (id, name, username)" do
    author = users(:user_one)
    ClinicalCase.create!(name: "ByAuthor", category: @category, status: :pending, user_id: author.id)

    get clinical_cases_url, headers: @auth_headers, as: :json
    assert_response :success

    row = JSON.parse(response.body)["clinical_cases"].find { |c| c["name"] == "ByAuthor" }
    assert_not_nil row
    assert_equal author.id, row["author"]["id"]
    assert_equal author.name, row["author"]["name"]
    assert_equal author.username, row["author"]["username"]
  end

  test "show exposes the author" do
    author = users(:user_one)
    cc = ClinicalCase.create!(name: "ShowAuthor", category: @category, status: :pending, user_id: author.id)

    get clinical_case_url(cc), headers: @auth_headers, as: :json
    assert_response :success
    assert_equal author.id, JSON.parse(response.body)["author"]["id"]
  end

  test "player does not get author or moderation_notes (privacy)" do
    author = users(:user_one)
    cc = ClinicalCase.create!(name: "Priv", category: @category, status: :published,
                              user_id: author.id, moderation_notes: "interna", rejection_reason: "x")

    # index como jugador
    get clinical_cases_url, headers: player_auth_headers(users(:user_two)), as: :json
    assert_response :success
    row = JSON.parse(response.body)["clinical_cases"].find { |c| c["id"] == cc.id }
    assert_not_nil row
    assert_not row.key?("author"), "player must not receive the author"
    assert_not row.key?("moderation_notes"), "player must not receive moderation_notes"
    assert_not row.key?("rejection_reason"), "player must not receive rejection_reason"

    # show como jugador (es el autor del caso: tampoco lo necesita)
    get clinical_case_url(cc), headers: player_auth_headers(author), as: :json
    assert_response :success
    body = JSON.parse(response.body)
    assert_not body.key?("author"), "the author viewing their own case must not receive author"
    assert_not body.key?("moderation_notes")
  end

  test "rejecting a case without rejection_reason is 422" do
    cc = ClinicalCase.create!(name: "ToReject", category: @category, status: :pending)

    put clinical_case_url(cc), params: { clinical_case: { status: "rejected" } }, headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert cc.reload.pending?, "status must not change without a reason"
  end

  test "rejecting a case with rejection_reason persists it" do
    cc = ClinicalCase.create!(name: "ToReject2", category: @category, status: :pending)

    put clinical_case_url(cc), params: { clinical_case: { status: "rejected", rejection_reason: "Falta info clinica" } }, headers: @auth_headers, as: :json
    assert_response :success
    cc.reload
    assert cc.rejected?
    assert_equal "Falta info clinica", cc.rejection_reason
  end

  test "moderation_notes is optional and saved on update" do
    cc = ClinicalCase.create!(name: "Notes", category: @category, status: :pending)

    put clinical_case_url(cc), params: { clinical_case: { moderation_notes: "Revisado, ok" } }, headers: @auth_headers, as: :json
    assert_response :success
    assert_equal "Revisado, ok", cc.reload.moderation_notes
  end

  # --- Validation Tests ---
  test "should not create clinical_case with invalid data" do
    assert_no_difference("ClinicalCase.count") do
      post clinical_cases_url, params: { clinical_case: @invalid_clinical_case_attrs }, headers: @auth_headers, as: :json
    end
    assert_response :unprocessable_content
  end

  test "should not update clinical_case with invalid data" do
    original_name = @existing_clinical_case.name # Changed from title
    put clinical_case_url(@existing_clinical_case), params: { clinical_case: { name: "" } }, headers: @auth_headers, as: :json # Changed from title
    assert_response :unprocessable_content
    @existing_clinical_case.reload
    @existing_clinical_case.reload
    assert_equal original_name, @existing_clinical_case.name # Changed from title
  end

  test "index includes questions_count per case without extra queries per case" do
    case_with_two = ClinicalCase.create!(name: "ConDos", category: @category, status: :published)
    case_with_two.questions.create!(text: "q1")
    case_with_two.questions.create!(text: "q2")
    case_with_none = ClinicalCase.create!(name: "SinNinguna", category: @category, status: :published)

    # Una sola consulta agregada de conteo (no una por caso).
    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      get clinical_cases_url, headers: @auth_headers, as: :json
    end
    assert_response :success

    cases = JSON.parse(response.body)["clinical_cases"].index_by { |c| c["id"] }
    assert_equal 2, cases[case_with_two.id]["questions_count"]
    assert_equal 0, cases[case_with_none.id]["questions_count"]

    # Casos en el indice de esta pagina + el conteo agregado no deben escalar con el numero de casos.
    assert_operator queries, :<, 12, "index must not run a query per case"
  end

  # --- Player visibility (solo published; el admin ve todo y filtra por status) ---
  test "player index only returns published cases" do
    player = users(:user_one)
    published = ClinicalCase.create!(name: "Pub", category: @category, status: :published)
    ClinicalCase.create!(name: "Pend", category: @category, status: :pending)
    ClinicalCase.create!(name: "Rej", category: @category, status: :rejected, rejection_reason: "no aplica")

    get clinical_cases_url, headers: admin_auth_headers(player), as: :json
    assert_response :success

    names = JSON.parse(response.body)["clinical_cases"].map { |c| c["name"] }
    assert_includes names, published.name
    assert_not_includes names, "Pend"
    assert_not_includes names, "Rej"
  end

  test "player index does not leak another user's pending case" do
    other = User.create!(email: "other-#{SecureRandom.hex(3)}@example.com", password: "password123", username: "other#{SecureRandom.hex(3)}")
    ClinicalCase.create!(name: "OtroPendiente", category: @category, status: :pending, user_id: other.id)

    get clinical_cases_url, headers: admin_auth_headers(users(:user_one)), as: :json
    assert_response :success

    names = JSON.parse(response.body)["clinical_cases"].map { |c| c["name"] }
    assert_not_includes names, "OtroPendiente"
  end

  test "player can see their own pending case by id" do
    player = users(:user_one)
    own_pending = ClinicalCase.create!(name: "MioPend", category: @category, status: :pending, user_id: player.id)

    get clinical_case_url(own_pending), headers: admin_auth_headers(player), as: :json
    assert_response :success
    assert_equal "MioPend", JSON.parse(response.body)["name"]
  end

  test "player cannot see another user's pending case by id" do
    other = User.create!(email: "other2-#{SecureRandom.hex(3)}@example.com", password: "password123", username: "other2#{SecureRandom.hex(3)}")
    other_pending = ClinicalCase.create!(name: "AjenoPend", category: @category, status: :pending, user_id: other.id)

    get clinical_case_url(other_pending), headers: admin_auth_headers(users(:user_one)), as: :json
    assert_response :not_found
  end

  test "player practice by category only returns published cases" do
    published = ClinicalCase.create!(name: "PubCat", category: @category, status: :published)
    ClinicalCase.create!(name: "PendCat", category: @category, status: :pending)

    get "#{clinical_cases_url}?category_id=#{@category.id}", headers: admin_auth_headers(users(:user_one)), as: :json
    assert_response :success

    names = JSON.parse(response.body)["clinical_cases"].map { |c| c["name"] }
    assert_includes names, published.name
    assert_not_includes names, "PendCat"
  end

  test "admin index can filter by status" do
    ClinicalCase.create!(name: "AdminPend", category: @category, status: :pending)
    ClinicalCase.create!(name: "AdminPub", category: @category, status: :published)

    get "#{clinical_cases_url}?status=pending", headers: @auth_headers, as: :json
    assert_response :success

    statuses = JSON.parse(response.body)["clinical_cases"].map { |c| c["status"] }.uniq
    assert_equal [ "pending" ], statuses
  end

  test "admin index still returns every status" do
    ClinicalCase.create!(name: "AdminAllPend", category: @category, status: :pending)

    get clinical_cases_url, headers: @auth_headers, as: :json
    assert_response :success

    statuses = JSON.parse(response.body)["clinical_cases"].map { |c| c["status"] }
    assert_includes statuses, "pending"
  end

  test "should allow player to create clinical_case and force pending status" do
    player_user = users(:user_one) # Assuming this is a player role (0)
    player_auth_headers = admin_auth_headers(player_user) # reusing helper for player token

    assert_difference("ClinicalCase.count", 1) do
      post clinical_cases_url, params: { clinical_case: @valid_clinical_case_attrs.merge(status: "published") }, headers: player_auth_headers, as: :json
    end
    assert_response :created
    response_json = JSON.parse(response.body)
    assert_equal "pending", response_json["status"], "Player contribution should be forced to pending"
  end

  test "player cannot set status, moderation_notes, or rejection_reason on create" do
    player_user = users(:user_one)

    assert_difference("ClinicalCase.count", 1) do
      assert_difference("Question.count", 1) do
        assert_difference("Answer.count", 2) do
          post clinical_cases_url,
               params: {
                 clinical_case: @valid_clinical_case_attrs.merge(
                   status: "published",
                   moderation_notes: "Aprobado por comite",
                   rejection_reason: "Motivo inyectado"
                 )
               },
               headers: player_auth_headers(player_user),
               as: :json
        end
      end
    end

    assert_response :created
    response_json = JSON.parse(response.body)
    created_case = ClinicalCase.find(response_json["id"])

    assert_equal "pending", created_case.status
    assert_nil created_case.moderation_notes
    assert_nil created_case.rejection_reason
    assert_equal @valid_clinical_case_attrs[:name], created_case.name
    assert_equal 1, created_case.questions.count
    assert_equal 2, created_case.questions.first.answers.count
    assert_not response_json.key?("moderation_notes")
    assert_not response_json.key?("rejection_reason")
  end

  test "admin can set status, moderation_notes, and rejection_reason on create" do
    assert_difference("ClinicalCase.count", 1) do
      post clinical_cases_url,
           params: {
             clinical_case: @valid_clinical_case_attrs.merge(
               status: "rejected",
               moderation_notes: "Nota interna de alta",
               rejection_reason: "Falta referencia bibliografica"
             )
           },
           headers: @auth_headers,
           as: :json
    end

    assert_response :created
    response_json = JSON.parse(response.body)
    created_case = ClinicalCase.find(response_json["id"])

    assert_equal "rejected", created_case.status
    assert_equal "Nota interna de alta", created_case.moderation_notes
    assert_equal "Falta referencia bibliografica", created_case.rejection_reason
    assert_equal "Nota interna de alta", response_json["moderation_notes"]
  end

  test "admin can set status, moderation_notes, and rejection_reason on update" do
    cc = ClinicalCase.create!(name: "ModerationUpdate", category: @category, status: :pending)

    put clinical_case_url(cc),
        params: {
          clinical_case: {
            status: "rejected",
            moderation_notes: "Revisado por admin",
            rejection_reason: "Falta diagnostico diferencial"
          }
        },
        headers: @auth_headers,
        as: :json

    assert_response :success
    cc.reload

    assert_equal "rejected", cc.status
    assert_equal "Revisado por admin", cc.moderation_notes
    assert_equal "Falta diagnostico diferencial", cc.rejection_reason
  end

  test "player cannot set nested question needs_review flag on create" do
    player_user = users(:user_one)
    attrs = @valid_clinical_case_attrs.merge(
      questions_attributes: [
        @valid_clinical_case_attrs[:questions_attributes].first.merge(needs_review: true)
      ]
    )

    assert_difference("ClinicalCase.count", 1) do
      assert_difference("Question.count", 1) do
        assert_difference("Answer.count", 2) do
          post clinical_cases_url,
               params: { clinical_case: attrs },
               headers: player_auth_headers(player_user),
               as: :json
        end
      end
    end

    assert_response :created
    created_case = ClinicalCase.find(JSON.parse(response.body)["id"])

    assert_equal "pending", created_case.status
    assert_equal 1, created_case.questions.count
    assert_not created_case.questions.first.needs_review
  end

  test "admin cannot clear nested question needs_review flag on update" do
    cc = ClinicalCase.create!(name: "ReviewFlagUpdate", category: @category, status: :pending)
    question = cc.questions.create!(text: "Pregunta pendiente de revision", needs_review: true)

    put clinical_case_url(cc),
        params: {
          clinical_case: {
            questions_attributes: [
              { id: question.id, text: "Pregunta editada por admin", needs_review: false }
            ]
          }
        },
        headers: @auth_headers,
        as: :json

    assert_response :success
    question.reload

    assert_equal "Pregunta editada por admin", question.text
    assert question.needs_review, "needs_review must not be cleared via clinical_cases#update"
  end

  test "player update returns forbidden with no persisted changes" do
    player_user = users(:user_one)
    cc = ClinicalCase.create!(
      name: "CasoOriginalJugador",
      category: @category,
      status: :pending,
      user_id: player_user.id
    )
    question = cc.questions.create!(text: "Pregunta original", needs_review: true)

    put clinical_case_url(cc),
        params: {
          clinical_case: {
            name: "CasoEditadoPorJugador",
            status: "published",
            moderation_notes: "Aprobado sin permiso",
            rejection_reason: "Motivo no autorizado",
            questions_attributes: [
              { id: question.id, text: "Pregunta alterada", needs_review: false }
            ]
          }
        },
        headers: player_auth_headers(player_user),
        as: :json

    assert_response :forbidden
    assert_equal "Acceso restringido a administradores", JSON.parse(response.body)["error"]

    cc.reload
    question.reload

    assert_equal "CasoOriginalJugador", cc.name
    assert_equal "pending", cc.status
    assert_nil cc.moderation_notes
    assert_nil cc.rejection_reason
    assert_equal "Pregunta original", question.text
    assert question.needs_review
  end

  test "player show omits is_correct and description from nested answers" do
    player = users(:player_one)
    published_case = ClinicalCase.create!(name: "CasoSeguro", description: "Descripcion", category: @category, status: :published)
    question = published_case.questions.create!(text: "Pregunta segura")
    question.answers.create!(text: "Opcion correcta", is_correct: true, description: "Explicacion secreta")
    question.answers.create!(text: "Opcion incorrecta", is_correct: false, description: "Otra explicacion")

    get "/clinical_cases/#{published_case.id}", headers: player_auth_headers(player), as: :json
    assert_response :success

    body = JSON.parse(response.body)
    answers = body["questions"].flat_map { |q| q["answers"] }
    assert_equal 2, answers.size
    answers.each do |answer|
      assert_equal %w[id question_id text], answer.keys.sort
      assert_not answer.key?("is_correct")
      assert_not answer.key?("description")
    end
  end

  test "player create omits is_correct and description from nested answers" do
    player = users(:player_one)

    post clinical_cases_url,
         params: { clinical_case: @valid_clinical_case_attrs },
         headers: player_auth_headers(player),
         as: :json
    assert_response :created

    body = JSON.parse(response.body)
    answers = body["questions"].flat_map { |q| q["answers"] }
    assert_equal 2, answers.size
    answers.each do |answer|
      assert_equal %w[id question_id text], answer.keys.sort
      assert_not answer.key?("is_correct")
      assert_not answer.key?("description")
    end
  end

  test "admin show still includes is_correct and description on nested answers" do
    published_case = ClinicalCase.create!(name: "CasoAdmin", description: "Descripcion", category: @category, status: :published)
    question = published_case.questions.create!(text: "Pregunta admin")
    question.answers.create!(text: "Opcion correcta", is_correct: true, description: "Explicacion admin")
    question.answers.create!(text: "Opcion incorrecta", is_correct: false, description: "Otra explicacion")

    get "/clinical_cases/#{published_case.id}", headers: @auth_headers, as: :json
    assert_response :success

    body = JSON.parse(response.body)
    answers = body["questions"].flat_map { |q| q["answers"] }
    assert_equal 2, answers.size
    answers.each do |answer|
      assert answer.key?("is_correct")
      assert answer.key?("description")
    end
  end

  # --- Rate limit, pending cap, and magic-byte image checks on create/update ---
  test "player create enforces rate limit and returns 429 when exceeded" do
    store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = store
    player = users(:player_one)
    headers = player_auth_headers(player)

    10.times do |i|
      post clinical_cases_url,
           params: { clinical_case: { name: "RateLimitCase #{i}", description: "Desc", category_id: @category.id } },
           headers: headers,
           as: :json
      assert_response :created
    end

    assert_no_difference("ClinicalCase.count") do
      post clinical_cases_url,
           params: { clinical_case: { name: "RateLimitCase Over", description: "Desc", category_id: @category.id } },
           headers: headers,
           as: :json
    end

    assert_response :too_many_requests
    assert_equal "60", response.headers["Retry-After"]
  ensure
    store&.clear
    ApplicationController.rate_limit_store = nil
  end

  test "admin create is not blocked by player rate limit" do
    store = ActiveSupport::Cache::MemoryStore.new
    ApplicationController.rate_limit_store = store

    11.times do |i|
      post clinical_cases_url,
           params: { clinical_case: { name: "AdminRateCase #{i}", description: "Desc", category_id: @category.id } },
           headers: @auth_headers,
           as: :json
      assert_response :created
    end
  ensure
    store&.clear
    ApplicationController.rate_limit_store = nil
  end

  test "player create enforces pending cap and returns 422 when reached" do
    player = users(:player_one)
    ClinicalCase::MAX_PENDING_PER_USER.times do |i|
      ClinicalCase.create!(name: "PendingCase #{i}", category: @category, status: :pending, user: player)
    end

    assert_no_difference("ClinicalCase.count") do
      post clinical_cases_url,
           params: { clinical_case: @valid_clinical_case_attrs },
           headers: player_auth_headers(player),
           as: :json
    end

    assert_response :unprocessable_content
    assert_equal ClinicalCase.pending_cap_error_message, JSON.parse(response.body)["error"]
  end

  test "admin create is not blocked by pending cap" do
    ClinicalCase::MAX_PENDING_PER_USER.times do |i|
      ClinicalCase.create!(name: "AdminPendingCase #{i}", category: @category, status: :pending, user: @admin_user)
    end

    assert_difference("ClinicalCase.count", 1) do
      post clinical_cases_url,
           params: { clinical_case: @valid_clinical_case_attrs.merge(status: "published") },
           headers: @auth_headers,
           as: :json
    end

    assert_response :created
    assert_equal "published", JSON.parse(response.body)["status"]
  end

  test "create rejects spoofed fake.png with plain-text payload and image/png content type" do
    player = users(:player_one)
    file = Tempfile.new([ "fake", ".png" ])
    file.write("not-an-image")
    file.rewind
    spoofed = Rack::Test::UploadedFile.new(file.path, "image/png", original_filename: "fake.png")

    assert_no_difference("ClinicalCase.count") do
      post clinical_cases_url,
           params: {
             clinical_case: {
               name: "SpoofedOnCreate",
               description: "Desc",
               category_id: @category.id,
               image: spoofed
             }
           },
           headers: player_auth_headers(player)
    end

    assert_response :unprocessable_content
    assert_equal "Image debe ser PNG o JPG", JSON.parse(response.body)["error"]
  ensure
    file&.close!
  end

  test "create rejects malformed non-file image parameter" do
    player = users(:player_one)

    assert_no_difference("ClinicalCase.count") do
      post clinical_cases_url,
           params: {
             clinical_case: {
               name: "MalformedImageOnCreate",
               description: "Desc",
               category_id: @category.id,
               image: "not-a-file"
             }
           },
           headers: player_auth_headers(player),
           as: :json
    end

    assert_response :unprocessable_content
    assert_equal "Image debe ser PNG o JPG", JSON.parse(response.body)["error"]
  end

  test "create allows valid png upload" do
    player = users(:player_one)
    png = fixture_file_upload("test/fixtures/files/sample.png", "image/png")

    assert_difference("ClinicalCase.count", 1) do
      post clinical_cases_url,
           params: {
             clinical_case: {
               name: "ValidPngOnCreate",
               description: "Desc",
               category_id: @category.id,
               image: png
             }
           },
           headers: player_auth_headers(player)
    end

    assert_response :created
    created_case = ClinicalCase.find(JSON.parse(response.body)["id"])
    assert created_case.image.attached?, "valid PNG should be attached on create"
  end

  test "create allows valid jpeg upload" do
    player = users(:player_one)
    file = Tempfile.new([ "valid", ".jpg" ])
    file.binmode
    file.write("\xFF\xD8\xFF\xE0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xFF\xD9".b)
    file.rewind
    jpeg = Rack::Test::UploadedFile.new(file.path, "image/jpeg", original_filename: "valid.jpg")

    assert_difference("ClinicalCase.count", 1) do
      post clinical_cases_url,
           params: {
             clinical_case: {
               name: "ValidJpegOnCreate",
               description: "Desc",
               category_id: @category.id,
               image: jpeg
             }
           },
           headers: player_auth_headers(player)
    end

    assert_response :created
    created_case = ClinicalCase.find(JSON.parse(response.body)["id"])
    assert created_case.image.attached?, "valid JPEG should be attached on create"
  ensure
    file&.close!
  end

  test "create allows blank image parameter" do
    player = users(:player_one)

    assert_difference("ClinicalCase.count", 1) do
      post clinical_cases_url,
           params: {
             clinical_case: {
               name: "BlankImageOnCreate",
               description: "Desc",
               category_id: @category.id,
               image: ""
             }
           },
           headers: player_auth_headers(player)
    end

    assert_response :created
    created_case = ClinicalCase.find(JSON.parse(response.body)["id"])
    assert_not created_case.image.attached?
  end

  test "update rejects spoofed fake.png without removing existing valid image" do
    cc = ClinicalCase.create!(name: "SpoofedOnUpdate", category: @category, status: :published)
    cc.image.attach(
      io: StringIO.new(File.binread(Rails.root.join("test/fixtures/files/sample.png"))),
      filename: "original.png",
      content_type: "image/png"
    )
    original_blob_id = cc.reload.image.blob_id

    file = Tempfile.new([ "fake", ".png" ])
    file.write("not-an-image")
    file.rewind
    spoofed = Rack::Test::UploadedFile.new(file.path, "image/png", original_filename: "fake.png")

    put clinical_case_url(cc),
        params: { clinical_case: { name: "UpdatedName", image: spoofed } },
        headers: @auth_headers

    assert_response :unprocessable_content
    assert_equal "Image debe ser PNG o JPG", JSON.parse(response.body)["error"]
    cc.reload
    assert_equal "SpoofedOnUpdate", cc.name
    assert cc.image.attached?, "existing valid image must remain attached"
    assert_equal original_blob_id, cc.image.blob_id
  ensure
    file&.close!
  end

  def case_with_questions(status: :pending, needs_review: false)
    cc = ClinicalCase.create!(name: "Revision", description: "Desc", category: @category, status: status)
    question = Question.create!(text: "Q?", clinical_case: cc, needs_review: needs_review)
    a1 = question.answers.create!(text: "A", is_correct: false)
    a2 = question.answers.create!(text: "B", is_correct: false)
    [ cc, question, a1, a2 ]
  end

  test "admin cannot publish through PUT without exactly one correct answer per question" do
    cc, _q, a1, a2 = case_with_questions
    a1.update!(is_correct: true)
    a2.update!(is_correct: true)

    put clinical_case_url(cc),
        params: { clinical_case: { name: "Otro nombre", status: "published" } },
        headers: @auth_headers, as: :json

    assert_response :unprocessable_content
    assert_equal "invalid_key", JSON.parse(response.body)["error_code"]
    assert_equal "pending", cc.reload.status
    assert_equal "Revision", cc.name
  end

  test "admin cannot publish through PUT when a question needs review" do
    cc, = case_with_questions(needs_review: true)

    put clinical_case_url(cc),
        params: { clinical_case: { status: "published" } },
        headers: @auth_headers, as: :json

    assert_response :unprocessable_content
    assert_equal "pending", cc.reload.status
  end

  test "admin can publish through PUT with nested answers setting one correct" do
    cc, question, a1, a2 = case_with_questions

    put clinical_case_url(cc),
        params: { clinical_case: {
          status: "published",
          questions_attributes: [ {
            id: question.id,
            answers_attributes: [
              { id: a1.id, is_correct: true },
              { id: a2.id, is_correct: false }
            ]
          } ]
        } },
        headers: @auth_headers, as: :json

    assert_response :success
    assert_equal "published", cc.reload.status
    assert_equal true, a1.reload.is_correct
    assert_equal false, a2.reload.is_correct
  end

  test "admin cannot create a published case without exactly one correct answer per question" do
    attrs = @valid_clinical_case_attrs.merge(
      status: "published",
      questions_attributes: [ {
        text: "Pregunta sin clave",
        answers_attributes: [ { text: "A", is_correct: false }, { text: "B", is_correct: false } ]
      } ]
    )

    assert_no_difference([ "ClinicalCase.count", "Question.count", "Answer.count" ]) do
      post clinical_cases_url, params: { clinical_case: attrs }, headers: @auth_headers, as: :json
    end

    assert_response :unprocessable_content
    assert_equal "invalid_key", JSON.parse(response.body)["error_code"]
  end

  test "admin cannot leave a published case without a valid key by omitting status in PUT" do
    cc, question, a1, a2 = case_with_questions(status: :published)
    a1.update!(is_correct: true)

    put clinical_case_url(cc),
        params: { clinical_case: {
          name: "Cambio rechazado",
          questions_attributes: [ {
            id: question.id,
            answers_attributes: [ { id: a1.id, is_correct: true }, { id: a2.id, is_correct: true } ]
          } ]
        } },
        headers: @auth_headers, as: :json

    assert_response :unprocessable_content
    assert_equal "invalid_key", JSON.parse(response.body)["error_code"]
    assert cc.reload.published?
    assert_equal "Revision", cc.name
    assert_equal true, a1.reload.is_correct
    assert_equal false, a2.reload.is_correct
  end

  test "admin can update nested answers on a published case without status when key stays valid" do
    cc, question, a1, a2 = case_with_questions(status: :published)
    a1.update!(is_correct: true)

    put clinical_case_url(cc),
        params: { clinical_case: {
          name: "Cambio permitido",
          questions_attributes: [ {
            id: question.id,
            answers_attributes: [ { id: a1.id, is_correct: false }, { id: a2.id, is_correct: true } ]
          } ]
        } },
        headers: @auth_headers, as: :json

    assert_response :success
    assert_equal "Cambio permitido", cc.reload.name
    assert_equal false, a1.reload.is_correct
    assert_equal true, a2.reload.is_correct
  end

  test "admin questions_count includes all case questions while players see only published ones" do
    cc = ClinicalCase.create!(name: "ConteoRevision", description: "Desc", category: @category, status: :published)
    Question.create!(text: "Visible", clinical_case: cc)
    Question.create!(text: "Pendiente", clinical_case: cc, status: :pending, needs_review: true)

    get "/clinical_cases?status=published", headers: @auth_headers
    assert_response :success
    admin_entry = JSON.parse(response.body)["clinical_cases"].find { |item| item["id"] == cc.id }
    assert_equal 2, admin_entry["questions_count"]

    get "/clinical_cases", headers: player_auth_headers(users(:player_one))
    assert_response :success
    player_entry = JSON.parse(response.body)["clinical_cases"].find { |item| item["id"] == cc.id }
    assert_equal 1, player_entry["questions_count"]
  end

  test "admin index and show expose rejection_reason and moderation_notes while non-admin omits both" do
    author = users(:player_one)
    rejected_case = ClinicalCase.create!(
      name: "CasoRechazadoConMotivo",
      description: "Desc",
      category: @category,
      user: author,
      status: :rejected,
      rejection_reason: "Falta referencia GPC",
      moderation_notes: "Pregunta 1: Revisar dosis."
    )
    published_case = ClinicalCase.create!(
      name: "CasoPublicadoConNotas",
      description: "Desc",
      category: @category,
      user: author,
      status: :published,
      moderation_notes: "Pregunta 1: Confirmada."
    )

    get "/clinical_cases?status=rejected", headers: @auth_headers
    assert_response :success
    admin_list_entry = JSON.parse(response.body)["clinical_cases"].find { |item| item["id"] == rejected_case.id }
    assert_equal "Falta referencia GPC", admin_list_entry["rejection_reason"]
    assert_equal "Pregunta 1: Revisar dosis.", admin_list_entry["moderation_notes"]

    get clinical_case_url(rejected_case), headers: @auth_headers
    assert_response :success
    admin_detail = JSON.parse(response.body)
    assert_equal "Falta referencia GPC", admin_detail["rejection_reason"]
    assert_equal "Pregunta 1: Revisar dosis.", admin_detail["moderation_notes"]

    author_headers = player_auth_headers(author)
    get "/clinical_cases", headers: author_headers
    assert_response :success
    player_list_entry = JSON.parse(response.body)["clinical_cases"].find { |item| item["id"] == published_case.id }
    assert_not_nil player_list_entry
    assert_not player_list_entry.key?("rejection_reason")
    assert_not player_list_entry.key?("moderation_notes")

    get clinical_case_url(rejected_case), headers: author_headers
    assert_response :success
    author_rejected_detail = JSON.parse(response.body)
    assert_not author_rejected_detail.key?("rejection_reason")
    assert_not author_rejected_detail.key?("moderation_notes")

    get clinical_case_url(published_case), headers: player_auth_headers(users(:player_two))
    assert_response :success
    other_player_detail = JSON.parse(response.body)
    assert_not other_player_detail.key?("rejection_reason")
    assert_not other_player_detail.key?("moderation_notes")
  end

  test "admin can persist moderation_notes through PUT" do
    cc, = case_with_questions(status: :pending)

    put clinical_case_url(cc),
        params: { clinical_case: { moderation_notes: "Pregunta 1: Confirmar criterio ST." } },
        headers: @auth_headers, as: :json

    assert_response :success
    assert_equal "Pregunta 1: Confirmar criterio ST.", cc.reload.moderation_notes
    assert_equal "Pregunta 1: Confirmar criterio ST.", JSON.parse(response.body)["moderation_notes"]
  end

  test "admin can reopen a rejected case to pending and publishable validation still applies" do
    cc, _question, _a1, _a2 = case_with_questions(status: :pending)
    cc.update!(status: :rejected, rejection_reason: "Falta referencia", moderation_notes: "Pregunta 1: Revisar dosis.")

    put clinical_case_url(cc),
        params: { clinical_case: { status: "pending" } },
        headers: @auth_headers, as: :json

    assert_response :success
    assert_equal "pending", cc.reload.status
    assert_equal "pending", JSON.parse(response.body)["status"]
    assert_equal "Pregunta 1: Revisar dosis.", cc.moderation_notes
    assert_equal "Pregunta 1: Revisar dosis.", JSON.parse(response.body)["moderation_notes"]

    put clinical_case_url(cc),
        params: { clinical_case: { status: "published" } },
        headers: @auth_headers, as: :json

    assert_response :unprocessable_content
    assert_equal "invalid_key", JSON.parse(response.body)["error_code"]
    assert_equal "pending", cc.reload.status
  end

  test "admin can reopen a rejected case with the numeric enum status" do
    cc, = case_with_questions(status: :pending)
    cc.update!(status: :rejected, rejection_reason: "Falta referencia", moderation_notes: "Pregunta 1: Revisar dosis.")

    put clinical_case_url(cc),
        params: { clinical_case: { status: 0 } },
        headers: @auth_headers, as: :json

    assert_response :success
    assert_equal "pending", cc.reload.status
    assert_equal "Pregunta 1: Revisar dosis.", cc.moderation_notes
  end

  test "stale reopen cannot unpublish or modify an already published case" do
    cc, _question, a1, _a2 = case_with_questions(status: :pending)
    a1.update!(is_correct: true)
    cc.update!(status: :published, moderation_notes: "Pregunta 1: Confirmada.")

    [ "pending", 0 ].each do |requested_status|
      put clinical_case_url(cc),
          params: { clinical_case: {
            status: requested_status,
            name: "Cambio obsoleto",
            moderation_notes: "Notas sobrescritas",
            rejection_reason: "Motivo obsoleto"
          } },
          headers: @auth_headers, as: :json

      assert_response :unprocessable_content
      assert_equal "invalid_transition", JSON.parse(response.body)["error_code"]
      cc.reload
      assert_equal "published", cc.status
      assert_equal "Revision", cc.name
      assert_equal "Pregunta 1: Confirmada.", cc.moderation_notes
      assert_nil cc.rejection_reason
      assert_equal true, a1.reload.is_correct
    end
  end

  test "admin can save edits to an already pending case when status pending is sent" do
    cc, = case_with_questions(status: :pending)

    [ "pending", 0 ].each_with_index do |requested_status, idx|
      put clinical_case_url(cc),
          params: { clinical_case: { name: "Borrador editado #{idx}", status: requested_status } },
          headers: @auth_headers, as: :json

      assert_response :success
      body = JSON.parse(response.body)
      assert_equal "pending", body["status"]
      assert_equal "Borrador editado #{idx}", body["name"]
      cc.reload
      assert_equal "pending", cc.status
      assert_equal "Borrador editado #{idx}", cc.name
    end
  end

  test "admin can save edits to a pending case when status is omitted" do
    cc, = case_with_questions(status: :pending)

    put clinical_case_url(cc),
        params: { clinical_case: { name: "Borrador sin status" } },
        headers: @auth_headers, as: :json

    assert_response :success
    cc.reload
    assert_equal "pending", cc.status
    assert_equal "Borrador sin status", cc.name
  end
end
