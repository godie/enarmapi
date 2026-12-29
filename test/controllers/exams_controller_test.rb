require "test_helper"

class ExamsControllerTest < ActionDispatch::IntegrationTest
  fixtures :users, :categories, :clinical_cases, :questions, :exams, :exam_questions # Added categories, clinical_cases

  setup do
    @admin_user = users(:admin)
    @auth_headers = admin_auth_headers(@admin_user)
    @category = categories(:one)

    # Questions to be used for exam associations
    @question1 = questions(:one) # From questions.yml
    @question2 = questions(:two) # From questions.yml

    # Simplified setup: Rely on fixtures being loaded correctly.
    # Ensure questions(:one) and questions(:two) are valid and associated with clinical_cases(:one) / clinical_cases(:two) in fixtures.
    # Ensure exams(:one) is valid and has associated exam_questions in fixtures.
    # The fixtures yml files are the source of truth for these associations.

    @existing_exam = exams(:exam_one_urgencias) # Changed from exams(:one)

    # Ensure @question1 and @question2 are valid for use in @valid_exam_attrs
    # If they might be nil due to sparse fixtures, this setup might need adjustment,
    # but the goal is to rely on well-defined fixtures.
    if @question1.nil? || @question2.nil?
      raise "Fixture setup error: questions :one or :two not found. Ensure questions.yml is populated and correctly associated."
    end
    if @existing_exam.nil?
      raise "Fixture setup error: exams :one not found. Ensure exams.yml is populated."
    end
    # It's also good practice for @existing_exam to have at least one exam_question for tests that rely on it.
    # This can be defined in exam_questions.yml. Example:
    # eq_one_q_one:
    #   exam: exam_one
    #   question: one
    #   points: 10
    #   position: 1

    @valid_exam_attrs = {
      name: "New Comprehensive Exam",
      description: "A detailed exam covering various topics.",
      category_id: @category.id,
      # available_from: Time.current, # Removed
      # available_to: 1.month.from_now, # Removed
      exam_questions_attributes: [
        { question_id: @question1.id, points: 10, position: 1 },
        { question_id: @question2.id, points: 5, position: 2 }
      ]
    }

    @invalid_exam_attrs = {
      name: "", # Invalid: name is blank
      description: "This exam is invalid."
    }
  end

  # --- Authentication Tests ---
  test "should get unauthorized on index without token" do
    get exams_url, as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on show without token" do
    get exam_url(@existing_exam), as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on create without token" do
    post exams_url, params: { exam: @valid_exam_attrs }, as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on update without token" do
    put exam_url(@existing_exam), params: { exam: { name: "New Name Attempt" } }, as: :json
    assert_response :unauthorized
  end

  test "should get unauthorized on destroy without token" do
    delete exam_url(@existing_exam), as: :json
    assert_response :unauthorized
  end

  # --- Player access (solo examenes activos, sin is_correct) ---
  test "player can list exams but only active ones" do
    inactive = Exam.create!(name: "Inactivo", category: @category, active: false)

    get exams_url, headers: player_auth_headers, as: :json
    assert_response :success

    ids = JSON.parse(response.body).map { |exam| exam["id"] }
    assert_includes ids, @existing_exam.id, "player must see active exams"
    assert_not_includes ids, inactive.id, "player must not see inactive exams"
  end

  test "player can show an active exam" do
    get exam_url(@existing_exam), headers: player_auth_headers, as: :json
    assert_response :success
  end

  test "player cannot show an inactive exam" do
    inactive = Exam.create!(name: "Inactivo", category: @category, active: false)

    get exam_url(inactive), headers: player_auth_headers, as: :json
    assert_response :not_found
  end

  test "player can filter exams by category" do
    get "#{exams_url}?category_id=#{@category.id}", headers: player_auth_headers, as: :json
    assert_response :success
    JSON.parse(response.body).each do |exam|
      assert_equal @category.id, exam["category_id"]
    end
  end

  test "admin still sees inactive exams" do
    inactive = Exam.create!(name: "Inactivo", category: @category, active: false)

    get exams_url, headers: @auth_headers, as: :json
    assert_response :success
    ids = JSON.parse(response.body).map { |exam| exam["id"] }
    assert_includes ids, inactive.id, "admin must see inactive exams"
  end

  # --- Campos nuevos (active/passing_score/time_limit) ---
  test "admin creates an exam with active, passing_score and time_limit" do
    post exams_url,
         params: { exam: @valid_exam_attrs.merge(active: false, passing_score: 80, time_limit: 45) },
         headers: @auth_headers, as: :json

    assert_response :created
    json = JSON.parse(response.body)
    assert_equal false, json["active"]
    assert_equal 80, json["passing_score"]
    assert_equal 45, json["time_limit"]
    exam = Exam.find(json["id"])
    assert_equal false, exam.active
    assert_equal 80, exam.passing_score
    assert_equal 45, exam.time_limit
  end

  test "admin updates active, passing_score and time_limit" do
    put exam_url(@existing_exam),
        params: { exam: { active: false, passing_score: 70, time_limit: 30 } },
        headers: @auth_headers, as: :json

    assert_response :success
    @existing_exam.reload
    assert_equal false, @existing_exam.active
    assert_equal 70, @existing_exam.passing_score
    assert_equal 30, @existing_exam.time_limit
  end

  # --- Paginacion (opt-in para no romper el contrato del front) ---
  test "index without page keeps returning a plain array (front compatible)" do
    get exams_url, headers: @auth_headers, as: :json
    assert_response :success
    assert_kind_of Array, JSON.parse(response.body)
  end

  test "index with page returns the paginated object" do
    Exam.create!(name: "Extra", category: @category)
    Exam.create!(name: "Extra2", category: @category)

    get "#{exams_url}?page=1&per_page=2", headers: @auth_headers, as: :json
    assert_response :success
    page1 = JSON.parse(response.body)
    assert_equal 1, page1["current_page"]
    assert_equal 2, page1["per_page"]
    assert_operator page1["total_entries"], :>, 2
    assert_equal 2, page1["exams"].size

    get "#{exams_url}?page=2&per_page=2", headers: @auth_headers, as: :json
    page2 = JSON.parse(response.body)
    assert_empty (page1["exams"].map { |e| e["id"] } & page2["exams"].map { |e| e["id"] }),
                 "pages must not overlap"
  end

  # --- CRUD Tests (as Admin) ---
  test "should get index of exams when authenticated" do
    get exams_url, headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_not_empty response_json, "Response should contain exams"
  end

  test "should create exam with nested exam_questions when authenticated" do
    assert_difference("Exam.count", 1) do
      assert_difference("ExamQuestion.count", @valid_exam_attrs[:exam_questions_attributes].size) do
        post exams_url, params: { exam: @valid_exam_attrs }, headers: @auth_headers, as: :json
      end
    end
    assert_response :created
    response_json = JSON.parse(response.body)
    assert_equal @valid_exam_attrs[:name], response_json["name"]
    assert_equal @valid_exam_attrs[:exam_questions_attributes].size, response_json["exam_questions"].size
    # Check if points and position are correctly set for the first exam_question
    first_eq_attrs = @valid_exam_attrs[:exam_questions_attributes][0]
    response_eq = response_json["exam_questions"].find { |eq| eq["question_id"] == first_eq_attrs[:question_id] }
    assert_equal first_eq_attrs[:points], response_eq["points"]
    assert_equal first_eq_attrs[:position], response_eq["position"]
  end

  test "should show exam with its questions (points, position) when authenticated" do
    get exam_url(@existing_exam), headers: @auth_headers, as: :json
    assert_response :success
    response_json = JSON.parse(response.body)
    assert_equal @existing_exam.name, response_json["name"]
    assert_not_nil response_json["exam_questions"], "Should include exam_questions"
    if @existing_exam.exam_questions.any?
      # Check details of the first exam_question from fixture/setup
      expected_eq = @existing_exam.exam_questions.order(:position).first
      response_eq = response_json["exam_questions"].find { |eq| eq["question_id"] == expected_eq.question_id }
      assert_equal expected_eq.points, response_eq["points"]
      assert_equal expected_eq.position, response_eq["position"]
    end
  end

  test "should update exam and its exam_questions when authenticated" do
    updated_name = "Updated Exam Name Super"
    # Modify existing ExamQuestion, add a new one, remove one
    existing_eq_to_update = @existing_exam.exam_questions.first
    # For adding a new one, ensure @question2 is not already part of @existing_exam from fixtures directly
    # For removing one, pick one if there are multiple, or the only one if that's the case.
    eq_to_destroy = @existing_exam.exam_questions.count > 1 ? @existing_exam.exam_questions.second : nil

    update_params = {
      name: updated_name,
      exam_questions_attributes: []
    }

    # Update existing EQ
    if existing_eq_to_update
      update_params[:exam_questions_attributes] << { id: existing_eq_to_update.id, points: 20 } # Update points
    end

    # Add new EQ (ensure @question2 is not already in this exam)
    unless @existing_exam.exam_questions.any? { |eq| eq.question_id == @question2.id }
      update_params[:exam_questions_attributes] << { question_id: @question2.id, points: 15, position: (existing_eq_to_update&.position || 0) + 1 }
    end

    # Destroy an EQ
    if eq_to_destroy
      update_params[:exam_questions_attributes] << { id: eq_to_destroy.id, _destroy: "1" }
    end

    # Calculate expected change in ExamQuestion count
    expected_eq_count_change = 0
    expected_eq_count_change += 1 unless @existing_exam.exam_questions.any? { |eq| eq.question_id == @question2.id } # for new one
    expected_eq_count_change -= 1 if eq_to_destroy # for destroyed one

    assert_difference("ExamQuestion.count", expected_eq_count_change) do
      put exam_url(@existing_exam), params: { exam: update_params }, headers: @auth_headers, as: :json
    end

    assert_response :success
    @existing_exam.reload
    assert_equal updated_name, @existing_exam.name
    if existing_eq_to_update
      assert_equal 20, existing_eq_to_update.reload.points
    end
    # The logic for adding @question2 was conditional:
    # unless @existing_exam.exam_questions.any? { |eq| eq.question_id == @question2.id }
    # And eq_to_destroy was set to the exam_question for @question2.
    # So, if it was destroyed, this assertion for its existence with 15 points is incorrect.
    # The assert_not ExamQuestion.exists?(eq_to_destroy.id) later will confirm its destruction.
    # Thus, we should not assert its presence here if it was targeted for destruction.
    if eq_to_destroy && eq_to_destroy.question_id == @question2.id
      # If @question2's exam_question was destroyed, we don't assert for its presence with 15 points.
    else
      # If @question2's exam_question was NOT destroyed (e.g. it wasn't present to begin with, so it was added), then assert.
      # This also covers the case where @question2 was not eq_to_destroy and was not pre-existing (so it was added).
      assert @existing_exam.exam_questions.any? { |eq| eq.question_id == @question2.id && eq.points == 15 }, "ExamQuestion for @question2 with 15 points should exist if not destroyed"
    end
    if eq_to_destroy
      assert_not ExamQuestion.exists?(eq_to_destroy.id)
    end
  end

  test "should destroy exam and its exam_questions when authenticated" do
    # Create a dedicated exam for this test to avoid fixture interference
    exam_to_destroy = Exam.create!(name: "To Be Deleted Exam", description: "Delete this one.", category: categories(:one))
    ExamQuestion.create!(exam: exam_to_destroy, question: @question1, points: 10, position: 1)
    ExamQuestion.create!(exam: exam_to_destroy, question: @question2, points: 5, position: 2)

    assert_difference("Exam.count", -1) do
      assert_difference("ExamQuestion.count", -exam_to_destroy.exam_questions.count) do # All its EQs should be deleted
        delete exam_url(exam_to_destroy), headers: @auth_headers, as: :json
      end
    end
    assert_response :no_content
  end

  # --- Validation Tests ---
  test "should not create exam with invalid data" do
    assert_no_difference("Exam.count") do
      post exams_url, params: { exam: @invalid_exam_attrs }, headers: @auth_headers, as: :json
    end
    assert_response :unprocessable_content
  end

  test "should not update exam with invalid data" do
    original_name = @existing_exam.name
    put exam_url(@existing_exam), params: { exam: { name: "" } }, headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    @existing_exam.reload
    assert_equal original_name, @existing_exam.name
  end

  test "should not create exam if nested exam_questions_attributes are invalid" do
    # Example: question_id is missing
    invalid_eq_attrs = @valid_exam_attrs.deep_dup
    invalid_eq_attrs[:exam_questions_attributes][0][:question_id] = nil

    assert_no_difference([ "Exam.count", "ExamQuestion.count" ]) do
      post exams_url, params: { exam: invalid_eq_attrs }, headers: @auth_headers, as: :json
    end
    assert_response :unprocessable_content # Or :bad_request depending on how model handles this
  end

  # --- Nested exam_questions: agregar / quitar / reordenar ---
  test "update can add, remove and reorder exam_questions" do
    exam = Exam.create!(name: "Editor", category: @category)
    eq_a = exam.exam_questions.create!(question: @question1, position: 1, points: 10)
    eq_b = exam.exam_questions.create!(question: @question2, position: 2, points: 5)
    new_question = Question.create!(text: "Suma", category: @category)

    put exam_url(exam), params: { exam: { exam_questions_attributes: [
      { id: eq_a.id, position: 3 },
      { id: eq_b.id, _destroy: true },
      { question_id: new_question.id, position: 1, points: 20 }
    ] } }, headers: @auth_headers, as: :json

    assert_response :success
    exam.reload
    assert_equal 2, exam.exam_questions.count
    assert_not ExamQuestion.exists?(eq_b.id), "removed question must be gone"
    assert_equal 3, eq_a.reload.position, "position must be updated"
    added = exam.exam_questions.find_by(question_id: new_question.id)
    assert_not_nil added
    assert_equal 1, added.position
    assert_equal 20, added.points
  end

  test "admin cannot publish an exam with questions needing key review" do
    exam = Exam.create!(name: "Pendiente", category: @category, active: false)
    exam.exam_questions.create!(question: @question1, position: 1)
    @question1.update!(needs_review: true)

    patch exam_url(exam), params: { exam: { active: true } }, headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert_not exam.reload.active
  end

  test "admin confirms a key manually then publishes the exam" do
    question = Question.create!(text: "Pregunta sintetica pendiente", category: @category, needs_review: true)
    exam = Exam.create!(name: "Por confirmar", category: @category, active: false)
    exam.exam_questions.create!(question: question, position: 1)

    # Aun sin respuesta correcta no se puede resolver la bandera.
    post "/exams/#{exam.id}/confirm_answer_keys", headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert question.reload.needs_review

    # El admin elige la opcion (puede corregir la sugerencia) y confirma.
    chosen = question.answers.create!(text: "Opcion sintetica", is_correct: false)
    post "/exams/#{exam.id}/confirm_answer_keys",
         params: { confirmations: [ { question_id: question.id, answer_id: chosen.id } ] },
         headers: @auth_headers, as: :json
    assert_response :success
    assert_not question.reload.needs_review
    assert chosen.reload.is_correct
    assert_not exam.reload.active, "la publicacion es un paso separado"

    patch exam_url(exam), params: { exam: { active: true } }, headers: @auth_headers, as: :json
    assert_response :success
    assert exam.reload.active
  end

  test "a player cannot confirm answer keys" do
    exam = Exam.create!(name: "Restringido", category: @category, active: false)

    post "/exams/#{exam.id}/confirm_answer_keys",
         headers: player_auth_headers(users(:player_one)), as: :json
    assert_response :forbidden
  end

  test "publishing an exam uses a real boolean cast" do
    [ "1", 1, "true", true ].each do |cast|
      exam = Exam.create!(name: "Cast #{cast}", category: @category, active: false)
      question = Question.create!(text: "Pendiente #{cast}", category: @category, needs_review: true)
      exam.exam_questions.create!(question: question, position: 1)

      patch exam_url(exam), params: { exam: { active: cast } }, headers: @auth_headers, as: :json
      assert_response :unprocessable_content, "active=#{cast.inspect} no debe publicar"
      assert_not exam.reload.active
    end
  end

  test "create with active true and nested pending questions is rejected" do
    question = Question.create!(text: "Pendiente anidada", category: @category, needs_review: true)

    assert_no_difference("Exam.count") do
      post exams_url, params: { exam: { name: "Anidado", category_id: @category.id, active: true,
                                        exam_questions_attributes: [ { question_id: question.id, position: 1 } ] } },
           headers: @auth_headers, as: :json
    end
    assert_response :unprocessable_content
  end

  test "attaching a pending question to an already active exam without sending active is rejected" do
    exam = Exam.create!(name: "Ya activo", category: @category, active: true)
    question = Question.create!(text: "Pendiente agregada", category: @category, needs_review: true)

    assert_no_difference("ExamQuestion.count") do
      patch exam_url(exam), params: { exam: { exam_questions_attributes: [
        { question_id: question.id, position: 1 }
      ] } }, headers: @auth_headers, as: :json
    end
    assert_response :unprocessable_content
    assert exam.reload.active
  end

  test "removing every correct answer invalidates the publication" do
    question = Question.create!(text: "Con clave", category: @category)
    answer = question.answers.create!(text: "Correcta", is_correct: true)
    exam = Exam.create!(name: "Publicado", category: @category, active: true)
    exam.exam_questions.create!(question: question, position: 1)

    answer.update!(is_correct: false)
    question.save!

    assert_not exam.reload.active
  end

  test "a started session cannot grade a question added later as pending" do
    player = users(:player_one)
    exam = Exam.create!(name: "En curso", category: @category, active: true)
    question = Question.create!(text: "Agregada despues", category: @category, needs_review: true)
    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)
    exam_question = exam.exam_questions.create!(question: question, position: 1)
    question.answers.create!(text: "Opcion", is_correct: false)

    patch "/user_exams/#{user_exam.id}",
          params: { answers: [ { exam_question_id: exam_question.id, answer_id: question.answers.first.id } ] },
          headers: player_auth_headers(player), as: :json

    assert_response :unprocessable_content
    assert_equal "in_progress", user_exam.reload.status
  end

  test "admin review shows suggestions and justification, player is denied" do
    exam = Exam.create!(name: "A revisar", category: @category, active: false)
    question = Question.create!(text: "Pregunta con sugerencia", category: @category,
                                needs_review: true,
                                key_suggestion_justification: "Justificacion sintetica")
    a = question.answers.create!(text: "Opcion A", suggested_correct: true)
    b = question.answers.create!(text: "Opcion B", suggested_correct: true)
    exam.exam_questions.create!(question: question, position: 1)

    get "/exams/#{exam.id}/review_answer_keys", headers: @auth_headers, as: :json
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal 1, body["questions"].size
    q = body["questions"].first
    assert_equal "Justificacion sintetica", q["key_suggestion_justification"]
    assert_equal [ true, true ], q["answers"].map { |x| x["suggested_correct"] }
    assert_equal [ a.id, b.id ], q["answers"].map { |x| x["id"] }

    get "/exams/#{exam.id}/review_answer_keys",
        headers: player_auth_headers(users(:player_one)), as: :json
    assert_response :forbidden
    refute_includes response.body, "Justificacion sintetica"
  end

  test "confirming corrects the suggestion and leaves exactly one correct answer" do
    exam = Exam.create!(name: "Correccion", category: @category, active: false)
    question = Question.create!(text: "Pregunta sugerida", category: @category,
                                needs_review: true, key_suggestion_justification: "Sugerencia")
    suggested = question.answers.create!(text: "Sugerida", suggested_correct: true)
    corrected = question.answers.create!(text: "Corregida", suggested_correct: false)
    exam.exam_questions.create!(question: question, position: 1)

    post "/exams/#{exam.id}/confirm_answer_keys",
         params: { confirmations: [ { question_id: question.id, answer_id: corrected.id } ] },
         headers: @auth_headers, as: :json
    assert_response :success

    assert corrected.reload.is_correct
    assert_not suggested.reload.is_correct
    assert_not question.reload.needs_review
    assert_equal 1, question.answers.where(is_correct: true).count
  end

  test "confirmation rejects duplicates, foreign answers and missing questions" do
    exam = Exam.create!(name: "Validaciones", category: @category, active: false)
    question = Question.create!(text: "Pregunta", category: @category, needs_review: true)
    answer = question.answers.create!(text: "Opcion")
    other_answer = Question.create!(text: "Otra", category: @category).answers.create!(text: "Ajena")
    exam.exam_questions.create!(question: question, position: 1)

    [ [ { question_id: question.id, answer_id: answer.id },
        { question_id: question.id, answer_id: answer.id } ],
      [ { question_id: question.id, answer_id: other_answer.id } ],
      [] ].each do |confirmations|
      post "/exams/#{exam.id}/confirm_answer_keys",
           params: { confirmations: confirmations }, headers: @auth_headers, as: :json
      assert_response :unprocessable_content
      assert question.reload.needs_review
      assert_equal 0, question.answers.where(is_correct: true).count
    end
  end

  # ---- #232 ronda 2: privacidad del catálogo ----
  def published_exam_with_suggestion
    question = Question.create!(text: "Pregunta con sugerencia", category: @category,
                                key_confirmation_required: true, needs_review: true,
                                key_suggestion_justification: "MARCADOR-SINTETICO-JUSTIFICACION")
    answer = question.answers.create!(text: "Opcion sugerida", suggested_correct: true)
    exam = Exam.create!(name: "Catalogo con sugerencias", category: @category, active: false)
    exam.exam_questions.create!(question: question, position: 1)
    post "/exams/#{exam.id}/confirm_answer_keys",
         params: { confirmations: [ { question_id: question.id, answer_id: answer.id } ] },
         headers: @auth_headers, as: :json
    assert_response :success
    patch exam_url(exam), params: { exam: { active: true } }, headers: @auth_headers, as: :json
    assert_response :success
    assert exam.reload.active
    [ exam, question, answer ]
  end

  test "no player representation of the exams catalog leaks suggestion fields" do
    exam, question, _answer = published_exam_with_suggestion
    player = users(:player_one)
    headers = player_auth_headers(player)

    [ "/exams", "/exams?page=1", "/exams/#{exam.id}" ].each do |path|
      get path, headers: headers, as: :json
      assert_response :success
      refute_includes response.body, "MARCADOR-SINTETICO-JUSTIFICACION", path
      refute_includes response.body, "suggested_correct", path
      refute_includes response.body, "key_suggestion_justification", path
    end

    # El admin las ve solo en la ruta de revision (ya no hay pendientes aqui).
    get "/exams/#{exam.id}/review_answer_keys", headers: @auth_headers, as: :json
    assert_response :success
    assert_equal [], JSON.parse(response.body)["questions"]
    assert_equal "MARCADOR-SINTETICO-JUSTIFICACION", question.reload.key_suggestion_justification
  end

  test "clinical case and user_exam player serializers hide suggestions after confirmation" do
    exam, question, _answer = published_exam_with_suggestion
    player = users(:player_one)
    case_record = ClinicalCase.create!(name: "Caso sintetico", description: "Descripcion",
                                       category: @category, status: :published)
    question.update!(clinical_case: case_record, category: nil)
    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)

    [ "/clinical_cases/#{case_record.id}", "/user_exams/#{user_exam.id}" ].each do |path|
      get path, headers: player_auth_headers(player), as: :json
      assert_response :success
      refute_includes response.body, "MARCADOR-SINTETICO-JUSTIFICACION", path
      refute_includes response.body, "suggested_correct", path
      refute_includes response.body, "key_suggestion_justification", path
    end
  end

  # ---- #232 ronda 2: writer unico a nivel modelo ----
  test "generic question PATCH cannot set is_correct on a pending imported question" do
    question = Question.create!(text: "Importada pendiente", category: @category,
                                key_confirmation_required: true, needs_review: true)
    answer = question.answers.create!(text: "Opcion")

    patch "/questions/#{question.id}",
          params: { question: { answers_attributes: [ { id: answer.id, is_correct: true } ] } },
          headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert_not answer.reload.is_correct
    assert question.reload.needs_review
  end

  test "nested clinical case edit cannot set is_correct on a pending imported question" do
    question = Question.create!(text: "Importada en caso", category: @category,
                                key_confirmation_required: true, needs_review: true)
    answer = question.answers.create!(text: "Opcion")
    case_record = ClinicalCase.create!(name: "Caso", description: "Desc", category: @category)
    question.update!(clinical_case: case_record, category: nil)

    patch "/clinical_cases/#{case_record.id}",
          params: { clinical_case: { questions_attributes: [
            { id: question.id, answers_attributes: [ { id: answer.id, is_correct: true } ] }
          ] } }, headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert_not answer.reload.is_correct
  end

  test "a confirmed imported question cannot end up with two or zero correct answers" do
    exam, question, answer = published_exam_with_suggestion
    second = question.answers.create!(text: "Segunda opcion")

    patch "/questions/#{question.id}",
          params: { question: { answers_attributes: [ { id: second.id, is_correct: true } ] } },
          headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert_not second.reload.is_correct
    assert_equal 1, question.answers.where(is_correct: true).count

    patch "/questions/#{question.id}",
          params: { question: { answers_attributes: [ { id: answer.id, is_correct: false } ] } },
          headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert answer.reload.is_correct
    assert exam.reload.active
  end

  # ---- #232 ronda 2: parser estricto de confirmaciones ----
  test "confirmation rejects malformed entries, duplicates, extras and missing ids" do
    exam = Exam.create!(name: "Parser", category: @category, active: false)
    question = Question.create!(text: "Pregunta pendiente", category: @category,
                                needs_review: true, key_confirmation_required: true)
    answer = question.answers.create!(text: "Opcion")
    exam.exam_questions.create!(question: question, position: 1)
    valid = { question_id: question.id, answer_id: answer.id }

    [ [ "texto" ], [ [ valid ] ], [ { question_id: { x: 1 }, answer_id: answer.id } ],
      [ { question_id: question.id, answer_id: [ answer.id, answer.id ] } ],
      [ { question_id: question.id, answer_id: { id: answer.id } } ],
      [ valid, valid ],
      [ valid, { question_id: 999999, answer_id: answer.id } ],
      [] ].each do |confirmations|
      post "/exams/#{exam.id}/confirm_answer_keys",
           params: { confirmations: confirmations }, headers: @auth_headers, as: :json
      assert_response :unprocessable_content, "confirmaciones=#{confirmations.inspect}"
      assert question.reload.needs_review
      assert_equal 0, question.answers.where(is_correct: true).count
    end

    # Strings decimales canonicos si son validos.
    post "/exams/#{exam.id}/confirm_answer_keys",
         params: { confirmations: [ { question_id: question.id.to_s, answer_id: answer.id.to_s } ] },
         headers: @auth_headers, as: :json
    assert_response :success
    assert answer.reload.is_correct
  end

  test "confirmation requires admin authentication" do
    exam = Exam.create!(name: "Restringido", category: @category, active: false)

    post "/exams/#{exam.id}/confirm_answer_keys", params: { confirmations: [] }, as: :json
    assert_response :unauthorized

    post "/exams/#{exam.id}/confirm_answer_keys", params: { confirmations: [] },
         headers: player_auth_headers(users(:player_one)), as: :json
    assert_response :forbidden
  end

  # ---- #232 ronda 2 (final): ciclo de vida y atomicidad ----
  test "destroying the only confirmed answer requires re-confirmation and blocks publish/start/grading" do
    exam, question, answer = published_exam_with_suggestion
    player = users(:player_one)

    patch "/questions/#{question.id}",
          params: { question: { answers_attributes: [ { id: answer.id, _destroy: "1" } ] } },
          headers: @auth_headers, as: :json
    assert_response :success
    assert question.reload.needs_review, "sin clave debe volver a revisión"
    assert_equal 0, question.answers.where(is_correct: true).count
    assert_not exam.reload.active

    patch exam_url(exam), params: { exam: { active: true } }, headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert_not exam.reload.active

    assert_no_difference "UserExam.count" do
      post "/user_exams", params: { exam_id: exam.id }, headers: player_auth_headers(player), as: :json
    end
    assert_response :unprocessable_content

    user_exam = UserExam.create!(user: player, exam: exam, status: "in_progress", started_at: Time.current)
    patch "/user_exams/#{user_exam.id}", params: { answers: [] },
          headers: player_auth_headers(player), as: :json
    assert_response :unprocessable_content
    assert_equal "in_progress", user_exam.reload.status
  end

  test "a manual nested edit that swaps the correct answer keeps the exam active" do
    exam = Exam.create!(name: "Edicion manual", category: @category, active: true)
    question = Question.create!(text: "Pregunta manual", category: @category)
    a = question.answers.create!(text: "A", is_correct: true)
    b = question.answers.create!(text: "B", is_correct: false)
    exam.exam_questions.create!(question: question, position: 1)

    patch "/questions/#{question.id}",
          params: { question: { answers_attributes: [
            { id: a.id, is_correct: false }, { id: b.id, is_correct: true }
          ] } }, headers: @auth_headers, as: :json
    assert_response :success
    assert exam.reload.active, "el estado final tiene una sola correcta"
    assert_equal 1, question.answers.where(is_correct: true).count
  end

  test "legacy imported questions still block activation by needs_review" do
    exam = Exam.create!(name: "Legado", category: @category, active: false)
    question = Question.create!(text: "Importada antigua", category: @category, needs_review: true)
    exam.exam_questions.create!(question: question, position: 1)

    patch exam_url(exam), params: { exam: { active: true } }, headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert_not exam.reload.active
  end

  test "confirming several pending questions is all-or-nothing (both orders)" do
    exam = Exam.create!(name: "Atomico", category: @category, active: false)
    q1 = Question.create!(text: "P1", category: @category,
                          needs_review: true, key_confirmation_required: true)
    a1 = q1.answers.create!(text: "A1")
    q2 = Question.create!(text: "P2", category: @category,
                          needs_review: true, key_confirmation_required: true)
    a2 = q2.answers.create!(text: "A2")
    foreign = q1.answers.create!(text: "Ajena a P2")
    exam.exam_questions.create!(question: q1, position: 1)
    exam.exam_questions.create!(question: q2, position: 2)

    valid = { question_id: q1.id, answer_id: a1.id }
    invalid = { question_id: q2.id, answer_id: foreign.id }
    [ [ valid, invalid ], [ invalid, valid ] ].each do |confirmations|
      post "/exams/#{exam.id}/confirm_answer_keys",
           params: { confirmations: confirmations }, headers: @auth_headers, as: :json
      assert_response :unprocessable_content
      assert q1.reload.needs_review, "no debe confirmarse parcialmente"
      assert q2.reload.needs_review
      assert_equal 0, Answer.where(question_id: [ q1.id, q2.id ], is_correct: true).count
    end

    post "/exams/#{exam.id}/confirm_answer_keys",
         params: { confirmations: [ valid, { question_id: q2.id, answer_id: a2.id } ] },
         headers: @auth_headers, as: :json
    assert_response :success
    assert_not q1.reload.needs_review
    assert_not q2.reload.needs_review
    assert_equal 1, q1.answers.where(is_correct: true).count
    assert_equal 1, q2.answers.where(is_correct: true).count
  end

  test "a question shared by two exams is confirmed once under stable locks" do
    question = Question.create!(text: "Compartida", category: @category,
                                needs_review: true, key_confirmation_required: true)
    answer = question.answers.create!(text: "Opcion")
    exam1 = Exam.create!(name: "Examen 1", category: @category, active: false)
    exam2 = Exam.create!(name: "Examen 2", category: @category, active: false)
    exam1.exam_questions.create!(question: question, position: 1)
    exam2.exam_questions.create!(question: question, position: 1)

    post "/exams/#{exam1.id}/confirm_answer_keys",
         params: { confirmations: [ { question_id: question.id, answer_id: answer.id } ] },
         headers: @auth_headers, as: :json
    assert_response :success
    assert_not question.reload.needs_review
    assert answer.reload.is_correct

    post "/exams/#{exam2.id}/confirm_answer_keys", params: { confirmations: [] },
         headers: @auth_headers, as: :json
    assert_response :success
    assert_equal 0, JSON.parse(response.body)["confirmed"]
  end

  test "the activation transition is blocked for an empty exam" do
    exam = Exam.create!(name: "Vacio a activar", category: @category, active: false)

    patch exam_url(exam), params: { exam: { active: true } }, headers: @auth_headers, as: :json
    assert_response :unprocessable_content
    assert_not exam.reload.active
  end

  test "update rejects adding the same question twice" do
    exam = Exam.create!(name: "Dup", category: @category)
    exam.exam_questions.create!(question: @question1, position: 1)

    assert_no_difference("ExamQuestion.count") do
      put exam_url(exam), params: { exam: { exam_questions_attributes: [
        { question_id: @question1.id, position: 2 }
      ] } }, headers: @auth_headers, as: :json
    end
    assert_response :unprocessable_content
  end

  # --- Grouped question counts in index & eager loading in show ---
  test "index returns questions_count including zero, omits exam_questions, and handles empty results" do
    category = Category.create!(name: "Conteo Especialidad")
    exam_with_two = Exam.create!(name: "Con Dos", category: category, active: false)
    exam_with_two.exam_questions.create!(question: @question1, position: 1, points: 10)
    exam_with_two.exam_questions.create!(question: @question2, position: 2, points: 5)
    exam_empty = Exam.create!(name: "Sin Preguntas", category: category, active: false)

    # Unpaginated plain-array contract
    get "#{exams_url}?category_id=#{category.id}", headers: @auth_headers, as: :json
    assert_response :success
    unpaginated = JSON.parse(response.body)
    assert_kind_of Array, unpaginated
    by_id = unpaginated.index_by { |e| e["id"] }
    assert_equal 2, by_id[exam_with_two.id]["questions_count"]
    assert_equal 0, by_id[exam_empty.id]["questions_count"]
    assert_not by_id[exam_with_two.id].key?("exam_questions")
    assert_not by_id[exam_empty.id].key?("exam_questions")

    # Paginated object contract
    get "#{exams_url}?category_id=#{category.id}&page=1&per_page=10", headers: @auth_headers, as: :json
    assert_response :success
    paginated = JSON.parse(response.body)
    assert_equal 1, paginated["current_page"]
    assert_equal 2, paginated["total_entries"]
    paginated_by_id = paginated["exams"].index_by { |e| e["id"] }
    assert_equal 2, paginated_by_id[exam_with_two.id]["questions_count"]
    assert_equal 0, paginated_by_id[exam_empty.id]["questions_count"]
    assert_not paginated_by_id[exam_with_two.id].key?("exam_questions")

    # Empty result set
    empty_category = Category.create!(name: "Especialidad Vacia")
    get "#{exams_url}?category_id=#{empty_category.id}", headers: @auth_headers, as: :json
    assert_response :success
    assert_equal [], JSON.parse(response.body)

    get "#{exams_url}?category_id=#{empty_category.id}&page=1&per_page=10", headers: @auth_headers, as: :json
    assert_response :success
    empty_paginated = JSON.parse(response.body)
    assert_equal 0, empty_paginated["total_entries"]
    assert_equal [], empty_paginated["exams"]
  end

  test "index runs a constant number of SQL queries as exams and questions grow" do
    category = Category.create!(name: "Escalado Index")
    create_exam_with_questions = lambda do |label, count|
      exam = Exam.create!(name: label, category: category, active: false)
      count.times do |i|
        q = Question.create!(text: "#{label} Q#{i}", category: category)
        exam.exam_questions.create!(question: q, position: i + 1, points: 10)
      end
      exam
    end

    create_exam_with_questions.call("Small Exam", 2)

    small_unpaginated_queries = count_sql_queries do
      get "#{exams_url}?category_id=#{category.id}", headers: @auth_headers, as: :json
    end
    assert_response :success

    small_paginated_queries = count_sql_queries do
      get "#{exams_url}?category_id=#{category.id}&page=1&per_page=20", headers: @auth_headers, as: :json
    end
    assert_response :success

    4.times { |idx| create_exam_with_questions.call("Large Exam #{idx}", 4) }
    Exam.create!(name: "Large Empty Exam", category: category, active: false)

    large_unpaginated_queries = count_sql_queries do
      get "#{exams_url}?category_id=#{category.id}", headers: @auth_headers, as: :json
    end
    assert_response :success

    large_paginated_queries = count_sql_queries do
      get "#{exams_url}?category_id=#{category.id}&page=1&per_page=20", headers: @auth_headers, as: :json
    end
    assert_response :success

    assert_equal small_unpaginated_queries, large_unpaginated_queries,
                 "unpaginated GET /exams query count must stay constant as exams and questions grow"
    assert_equal small_paginated_queries, large_paginated_queries,
                 "paginated GET /exams query count must stay constant as exams and questions grow"
  end

  test "show runs a constant number of SQL queries as questions grow and preserves nested payload" do
    category = Category.create!(name: "Escalado Show")
    small_exam = Exam.create!(name: "Show Small", category: category, active: false)
    q_small = Question.create!(text: "Show small question", category: category)
    small_exam.exam_questions.create!(question: q_small, position: 1, points: 10)

    large_exam = Exam.create!(name: "Show Large", category: category, active: false)
    6.times do |i|
      q = Question.create!(text: "Show large question #{i}", category: category)
      large_exam.exam_questions.create!(question: q, position: i + 1, points: 10 + i)
    end

    small_queries = count_sql_queries do
      get exam_url(small_exam), headers: @auth_headers, as: :json
    end
    assert_response :success

    large_queries = count_sql_queries do
      get exam_url(large_exam), headers: @auth_headers, as: :json
    end
    assert_response :success

    assert_equal small_queries, large_queries,
                 "GET /exams/:id query count must stay constant as question count grows"

    body = JSON.parse(response.body)
    assert_equal 6, body["exam_questions"].size
    assert_equal "Show large question 0", body["exam_questions"].first.dig("question", "text")
    assert_equal 10, body["exam_questions"].first["points"]
    assert_equal 1, body["exam_questions"].first["position"]
  end

  private

  def count_sql_queries(&block)
    queries = 0
    counter = lambda do |*, payload|
      next if payload[:name] == "SCHEMA"
      next if payload[:sql].match?(/\A(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)

      queries += 1
    end
    ActiveRecord::Base.uncached do
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    end
    queries
  end
end
