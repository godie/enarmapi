require "test_helper"

class AiControllerTest < ActionDispatch::IntegrationTest
  include AuthenticationHelpers
  fixtures :users, :categories

  setup do
    @auth_headers = admin_auth_headers(users(:admin))
    # El servicio de IA requiere GOOGLE_API_KEY; sin ella los endpoints
    # responden 503 con un mensaje de "no disponible".
    @prev_key = ENV["GOOGLE_API_KEY"]
    ENV["GOOGLE_API_KEY"] = "synthetic-test-key"
    GenerativeAiService.stubs(:configured?).returns(true)
  end

  teardown do
    @prev_key.nil? ? ENV.delete("GOOGLE_API_KEY") : ENV["GOOGLE_API_KEY"] = @prev_key
  end

  test "should get generate_question" do
    fake_response_from_service = {
      "question" => "This is a mocked question?",
      "answers" => [
        { "text" => "Correct mock answer", "is_correct" => true },
        { "text" => "Wrong mock answer", "is_correct" => false }
      ]
    }
    GenerativeAiService.stubs(:generate_question).returns(fake_response_from_service)

    post "/ai/generate_question", params: { prompt: "test" }, headers: @auth_headers

    assert_response :success
    assert_equal fake_response_from_service.to_json, @response.body
  end

  test "should get generate_clinical_case" do
    fake_case = { "name" => "Mocked Case", "description" => "A case from a mock." }
    GenerativeAiService.stubs(:generate_clinical_case).returns(fake_case)

    post "/ai/generate_clinical_case", params: { prompt: "test" }, headers: @auth_headers

    assert_response :success
    assert_equal fake_case.to_json, @response.body
  end

  test "should bulk create exam from pdf" do
    category = categories(:one)
    fake_parsed_data = {
      "exam_name" => "Mocked Exam",
      "clinical_cases" => [
        {
          "name" => "Case 1",
          "description" => "Description 1",
          "questions" => [
            {
              "text" => "Q1", "key_ref" => "1",
              "answers" => [
                { "text" => "A1", "is_correct" => false },
                { "text" => "A2", "is_correct" => false }
              ]
            }
          ]
        }
      ],
      "standalone_questions" => [
        {
          "text" => "Q2", "key_ref" => "2",
          "answers" => [
            { "text" => "A3", "is_correct" => false },
            { "text" => "A4", "is_correct" => false }
          ]
        }
      ]
    }

    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(fake_parsed_data)

    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    assert_difference "Exam.count", 1 do
      assert_difference "ClinicalCase.count", 1 do
        assert_difference "Question.count", 2 do
          assert_difference "Answer.count", 4 do
            assert_difference "ExamQuestion.count", 2 do
              post "/ai/bulk_create_exam",
                params: { file: file, category_id: category.id },
                headers: @auth_headers
            end
          end
        end
      end
    end

    assert_response :created
    json_response = JSON.parse(@response.body)
    assert_equal "Mocked Exam", json_response["name"]
    assert_equal 2, json_response["exam_questions"].length
    assert_equal 2, json_response.dig("warnings", "needs_review_questions")
    assert_not Exam.find_by!(name: "Mocked Exam").active
  end

  # Un PDF sin clave + respuesta del modelo que inventa tabla Y marcas:
  # la salida de la IA nunca puede fijar is_correct.
  test "an invented key and marks are never trusted" do
    category = categories(:one)
    fake_parsed_data = {
      "exam_name" => "Fabricated Synthetic Exam",
      "answer_key_text" => "1. B",
      "standalone_questions" => [
        {
          "text" => "Q-fabricated", "key_ref" => "1", "key_status" => "found",
          "answers" => [ { "text" => "A", "is_correct" => false },
                         { "text" => "B", "is_correct" => true } ]
        }
      ]
    }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(fake_parsed_data)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: category.id }, headers: @auth_headers
    assert_response :created

    question = Question.find_by!(text: "Q-fabricated")
    assert question.needs_review
    assert_empty question.answers.where(is_correct: true)
    assert_not Exam.find_by!(name: "Fabricated Synthetic Exam").active
  end

  test "the importer stores suggestions and justification without confirming a key" do
    category = categories(:one)
    fake_parsed_data = {
      "exam_name" => "Suggested Synthetic Exam",
      "standalone_questions" => [
        {
          "text" => "Q-suggested", "key_ref" => "1",
          "suggested_letters" => [ "B", "C" ],
          "suggestion_justification" => "Justificacion sintetica de la sugerencia",
          "answers" => [ { "text" => "A", "is_correct" => false },
                         { "text" => "B", "is_correct" => true },
                         { "text" => "C", "is_correct" => false } ]
        }
      ]
    }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(fake_parsed_data)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: category.id }, headers: @auth_headers
    assert_response :created

    question = Question.find_by!(text: "Q-suggested")
    assert question.needs_review
    assert_equal "Justificacion sintetica de la sugerencia", question.key_suggestion_justification
    assert_equal [ "B", "C" ], question.answers.where(suggested_correct: true).order(:id).pluck(:text)
    assert_empty question.answers.where(is_correct: true)
    assert_not Exam.find_by!(name: "Suggested Synthetic Exam").active
  end

  test "invalid or absent suggestions are ignored safely" do
    category = categories(:one)
    fake_parsed_data = {
      "exam_name" => "Bad Suggestions",
      "standalone_questions" => [
        {
          "text" => "Q-bad", "key_ref" => "1",
          "suggested_letters" => [ "Z", "B", 7 ],
          "suggestion_justification" => 123,
          "answers" => [ { "text" => "A", "is_correct" => false },
                         { "text" => "B", "is_correct" => false } ]
        }
      ]
    }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(fake_parsed_data)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: category.id }, headers: @auth_headers
    assert_response :created

    question = Question.find_by!(text: "Q-bad")
    assert_nil question.key_suggestion_justification
    assert_equal [ "B" ], question.answers.where(suggested_correct: true).pluck(:text)
    assert_empty question.answers.where(is_correct: true)
  end

  test "an exam with questions needing key review cannot be started or answered" do
    category = categories(:one)
    fake_parsed_data = {
      "exam_name" => "Pending Synthetic Exam",
      "answer_key_text" => "",
      "standalone_questions" => [
        {
          "text" => "Q-no-key", "key_ref" => "1", "key_status" => "found",
          "answers" => [ { "text" => "A", "is_correct" => true },
                         { "text" => "B", "is_correct" => false } ]
        }
      ]
    }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(fake_parsed_data)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: category.id }, headers: @auth_headers
    assert_response :created

    exam = Exam.find_by!(name: "Pending Synthetic Exam")
    assert_not exam.active
    question = exam.questions.first
    assert question.needs_review

    player = users(:player_one)
    assert_no_difference "UserExam.count" do
      post "/user_exams", params: { exam_id: exam.id }, headers: player_auth_headers(player), as: :json
    end
    assert_response :unprocessable_content

    # La practica tampoco califica preguntas sin clave confirmada.
    assert_no_difference "UserAnswer.count" do
      post "/user_answers", params: { user_answers: [ { question_id: question.id,
                                                        answer_id: question.answers.first.id } ] },
           headers: player_auth_headers(player), as: :json
    end
    assert_response :unprocessable_content
  end

  test "an empty exam is rejected" do
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(
      { "exam_name" => "Empty", "answer_key_text" => "", "standalone_questions" => [] }
    )
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    assert_no_difference "Exam.count" do
      post "/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id }, headers: @auth_headers
    end
    assert_response :unprocessable_content
  end

  test "a single-option question is rejected" do
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(
      { "exam_name" => "Bad", "standalone_questions" => [
        { "text" => "Q", "key_ref" => "1", "answers" => [ { "text" => "A", "is_correct" => false } ] }
      ] }
    )
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    assert_no_difference "Exam.count" do
      post "/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id }, headers: @auth_headers
    end
    assert_response :unprocessable_content
  end

  test "a question without key_ref is rejected" do
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(
      { "exam_name" => "Bad", "standalone_questions" => [
        { "text" => "Q", "answers" => [ { "text" => "A", "is_correct" => false },
                                        { "text" => "B", "is_correct" => false } ] }
      ] }
    )
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    assert_no_difference "Exam.count" do
      post "/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id }, headers: @auth_headers
    end
    assert_response :unprocessable_content
  end

  test "duplicate key_ref is rejected" do
    q = ->(ref) { { "text" => "Q#{ref}", "key_ref" => ref,
                    "answers" => [ { "text" => "A", "is_correct" => false },
                                   { "text" => "B", "is_correct" => false } ] } }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(
      { "exam_name" => "Dup", "standalone_questions" => [ q.call("1"), q.call("1") ] }
    )
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    assert_no_difference "Exam.count" do
      post "/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id }, headers: @auth_headers
    end
    assert_response :unprocessable_content
  end

  test "provider failure text never reaches logs or the response" do
    marker = "SENSITIVE-SYNTHETIC-MARKER-7B2"
    category = categories(:one)
    GenerativeAiService.stubs(:parse_pdf_to_exam).raises(StandardError, "provider said: #{marker}")
    logged = []
    Rails.logger.stubs(:error).with { |message| logged << message.to_s; true }
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: category.id }, headers: @auth_headers

    assert_response :unprocessable_content
    refute_includes @response.body, marker
    refute_includes logged.join, marker
  end

  test "provider exception inside the service logs only a fixed label" do
    marker = "SENSITIVE-SYNTHETIC-MARKER-4C9"
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |_args|
      raise StandardError, "provider said: #{marker}"
    end
    GenerativeAiService.stubs(:client).returns(fake_client)
    logged = []
    Rails.logger.stubs(:error).with { |message| logged << message.to_s; true }
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id }, headers: @auth_headers

    assert_response :unprocessable_content
    refute_includes @response.body, marker
    assert_includes logged.join, "PDF parse failed"
    refute_includes logged.join, marker
  end

  test "returns 503 if the service loses configuration during parsing" do
    GenerativeAiService.stubs(:configured?).returns(true)
    GenerativeAiService.stubs(:parse_pdf_to_exam).raises(GenerativeAiService::NotConfigured,
                                                         GenerativeAiService::MESSAGE)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id }, headers: @auth_headers

    assert_response :service_unavailable
    assert_equal false, JSON.parse(@response.body)["available"]
  end

  test "returns 503 when the AI service is not configured" do
    GenerativeAiService.stubs(:configured?).returns(false)

    post "/ai/generate_question", params: { prompt: "test" }, headers: @auth_headers

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end

  test "bulk_create_exam rejects non-PDF file with .pdf extension without calling AI service" do
    GenerativeAiService.expects(:parse_pdf_to_exam).never

    Tempfile.create([ "spoof", ".pdf" ]) do |tmp|
      tmp.write("plain text pretending to be a pdf")
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, "application/pdf")

      assert_no_difference "Exam.count" do
        post "/ai/bulk_create_exam",
          params: { file: file, category_id: categories(:one).id },
          headers: @auth_headers
      end
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], "PDF"
  end

  test "bulk_create_exam rejects non-file string parameter without calling AI service" do
    GenerativeAiService.expects(:parse_pdf_to_exam).never

    assert_no_difference "Exam.count" do
      post "/ai/bulk_create_exam",
        params: { file: "not-an-uploaded-file", category_id: categories(:one).id },
        headers: @auth_headers
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], "PDF"
  end

  test "bulk_create_exam rejects empty PDF file without calling AI service" do
    GenerativeAiService.expects(:parse_pdf_to_exam).never

    Tempfile.create([ "empty", ".pdf" ]) do |tmp|
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, "application/pdf")

      assert_no_difference "Exam.count" do
        post "/ai/bulk_create_exam",
          params: { file: file, category_id: categories(:one).id },
          headers: @auth_headers
      end
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], "vacío"
  end

  test "bulk_create_exam rejects oversized PDF file without calling AI service" do
    GenerativeAiService.expects(:parse_pdf_to_exam).never

    Tempfile.create([ "oversized", ".pdf" ]) do |tmp|
      tmp.binmode
      tmp.write("%PDF-1.4\n")
      tmp.write("0" * GenerativeAiService::MAX_PDF_SIZE)
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, "application/pdf")

      assert_no_difference "Exam.count" do
        post "/ai/bulk_create_exam",
          params: { file: file, category_id: categories(:one).id },
          headers: @auth_headers
      end
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], "15 MB"
  end

  test "bulk_create_exam rewinds valid PDF before passing to AI service" do
    observed_bytes = nil
    fake_parsed_data = {
      "exam_name" => "Rewound Exam",
      "standalone_questions" => [
        {
          "text" => "Q1", "key_ref" => "1",
          "answers" => [
            { "text" => "A1", "is_correct" => false },
            { "text" => "A2", "is_correct" => false }
          ]
        }
      ]
    }

    GenerativeAiService.stubs(:parse_pdf_to_exam).with do |uploaded|
      observed_bytes = uploaded.read
      true
    end.returns(fake_parsed_data)

    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")
    post "/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id }, headers: @auth_headers

    assert_response :created
    assert_equal File.binread(Rails.root.join("test/fixtures/files/test.pdf")), observed_bytes
  end
end
