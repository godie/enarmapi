require "test_helper"

class AiControllerTest < ActionDispatch::IntegrationTest
  include AuthenticationHelpers
  include ActiveJob::TestHelper
  fixtures :users, :categories

  setup do
    @admin = users(:admin)
    @player = users(:player_one)
    @auth_headers = admin_auth_headers(@admin)
    # El servicio de IA requiere GOOGLE_API_KEY; sin ella los endpoints
    # responden 503 con un mensaje de "no disponible".
    @prev_key = ENV["GOOGLE_API_KEY"]
    ENV["GOOGLE_API_KEY"] = "synthetic-test-key"
    GenerativeAiService.stubs(:configured?).returns(true)
    clear_enqueued_jobs
  end

  teardown do
    @prev_key.nil? ? ENV.delete("GOOGLE_API_KEY") : ENV["GOOGLE_API_KEY"] = @prev_key
    clear_enqueued_jobs
  end

  def post_and_poll(path, params:, headers: @auth_headers)
    post path, params: params, headers: headers
    assert_response :accepted
    accepted = json_response
    assert accepted["job_id"].present?
    assert_equal "queued", accepted["status"]

    perform_enqueued_jobs

    get "/v2/ai/jobs/#{accepted['job_id']}", headers: headers
    assert_response :success
    json_response
  end

  test "should enqueue generate_question with HTTP 202 and return result on poll" do
    fake_response_from_service = {
      "question" => "This is a mocked question?",
      "answers" => [
        { "text" => "Correct mock answer", "is_correct" => false },
        { "text" => "Wrong mock answer", "is_correct" => false }
      ]
    }
    GenerativeAiService.stubs(:generate_question).returns(fake_response_from_service)

    job = post_and_poll("/ai/generate_question", params: { prompt: "test" })

    assert_equal "completed", job["status"]
    assert_equal "generate_question", job["kind"]
    assert_equal fake_response_from_service, job["result"]
  end

  test "should enqueue generate_clinical_case with HTTP 202 and return result on poll" do
    fake_case = { "name" => "Mocked Case", "description" => "A case from a mock." }
    GenerativeAiService.stubs(:generate_clinical_case).returns(fake_case)

    job = post_and_poll("/ai/generate_clinical_case", params: { prompt: "test" })

    assert_equal "completed", job["status"]
    assert_equal "generate_clinical_case", job["kind"]
    assert_equal fake_case, job["result"]
  end

  test "admin AI job status is accessible to admins and forbidden (404) to players" do
    fake_case = { "name" => "Admin Case", "description" => "Details." }
    GenerativeAiService.stubs(:generate_clinical_case).returns(fake_case)

    post "/ai/generate_clinical_case", params: { prompt: "test" }, headers: @auth_headers
    assert_response :accepted
    job_id = json_response["job_id"]
    perform_enqueued_jobs

    # Non-admin player gets 404
    get "/v2/ai/jobs/#{job_id}", headers: player_auth_headers(@player)
    assert_response :not_found

    # Another admin gets 200
    other_admin = User.create!(email: "other-admin@example.com", password: "password123", username: "otheradmin", role: :admin)
    get "/v2/ai/jobs/#{job_id}", headers: admin_auth_headers(other_admin)
    assert_response :success
    assert_equal "completed", json_response["status"]
    assert_equal fake_case, json_response["result"]
  end

  test "should bulk create exam from pdf via background job and purge temporary PDF blob" do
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

    job = nil
    assert_difference "Exam.count", 1 do
      assert_difference "ClinicalCase.count", 1 do
        assert_difference "Question.count", 2 do
          assert_difference "Answer.count", 4 do
            assert_difference "ExamQuestion.count", 2 do
              job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: category.id })
            end
          end
        end
      end
    end

    assert_equal "completed", job["status"]
    assert_equal "bulk_create_exam", job["kind"]
    result = job["result"]
    assert_equal "Mocked Exam", result["name"]
    assert_equal 2, result["exam_questions"].length
    assert_equal 2, result.dig("warnings", "needs_review_questions")
    assert_not Exam.find_by!(name: "Mocked Exam").active
    assert_not AiJob.find(job["job_id"]).source_file.attached?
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

    job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: category.id })
    assert_equal "completed", job["status"]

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

    job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: category.id })
    assert_equal "completed", job["status"]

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

    job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: category.id })
    assert_equal "completed", job["status"]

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

    job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: category.id })
    assert_equal "completed", job["status"]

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

  test "an empty exam is rejected in background job" do
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(
      { "exam_name" => "Empty", "answer_key_text" => "", "standalone_questions" => [] }
    )
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    job = nil
    assert_no_difference "Exam.count" do
      job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id })
    end
    assert_equal "failed", job["status"]
    assert_equal "No se pudo importar el examen", job["error"]
    assert_not AiJob.find(job["job_id"]).source_file.attached?
  end

  test "a single-option question is rejected" do
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(
      { "exam_name" => "Bad", "standalone_questions" => [
        { "text" => "Q", "key_ref" => "1", "answers" => [ { "text" => "A", "is_correct" => false } ] }
      ] }
    )
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    job = nil
    assert_no_difference "Exam.count" do
      job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id })
    end
    assert_equal "failed", job["status"]
  end

  test "a question without key_ref is rejected" do
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(
      { "exam_name" => "Bad", "standalone_questions" => [
        { "text" => "Q", "answers" => [ { "text" => "A", "is_correct" => false },
                                        { "text" => "B", "is_correct" => false } ] }
      ] }
    )
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    job = nil
    assert_no_difference "Exam.count" do
      job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id })
    end
    assert_equal "failed", job["status"]
  end

  test "duplicate key_ref is rejected" do
    q = ->(ref) { { "text" => "Q#{ref}", "key_ref" => ref,
                    "answers" => [ { "text" => "A", "is_correct" => false },
                                   { "text" => "B", "is_correct" => false } ] } }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(
      { "exam_name" => "Dup", "standalone_questions" => [ q.call("1"), q.call("1") ] }
    )
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    job = nil
    assert_no_difference "Exam.count" do
      job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id })
    end
    assert_equal "failed", job["status"]
  end

  test "provider failure text never reaches logs or the job response" do
    marker = "SENSITIVE-SYNTHETIC-MARKER-7B2"
    category = categories(:one)
    GenerativeAiService.stubs(:parse_pdf_to_exam).raises(StandardError, "provider said: #{marker}")
    logged = []
    Rails.logger.stubs(:error).with { |message| logged << message.to_s; true }
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: category.id })

    assert_equal "failed", job["status"]
    refute_includes job.to_json, marker
    refute_includes logged.join, marker
    assert_not AiJob.find(job["job_id"]).source_file.attached?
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

    job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id })

    assert_equal "failed", job["status"]
    refute_includes job.to_json, marker
    assert_includes logged.join, "PDF parse failed"
    refute_includes logged.join, marker
  end

  test "marks job failed with available false if the service loses configuration during parsing" do
    GenerativeAiService.stubs(:configured?).returns(true)
    GenerativeAiService.stubs(:parse_pdf_to_exam).raises(GenerativeAiService::NotConfigured,
                                                         GenerativeAiService::MESSAGE)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id })

    assert_equal "failed", job["status"]
    assert_equal 503, job["error_status"]
    assert_equal false, job["available"]
  end

  test "returns 503 when the AI service is not configured" do
    GenerativeAiService.stubs(:configured?).returns(false)

    assert_no_enqueued_jobs do
      post "/ai/generate_question", params: { prompt: "test" }, headers: @auth_headers
    end

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end

  test "bulk_create_exam rejects non-PDF file with .pdf extension synchronously without enqueuing" do
    GenerativeAiService.expects(:parse_pdf_to_exam).never

    Tempfile.create([ "spoof", ".pdf" ]) do |tmp|
      tmp.write("plain text pretending to be a pdf")
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, "application/pdf")

      assert_no_enqueued_jobs do
        assert_no_difference "Exam.count" do
          post "/ai/bulk_create_exam",
            params: { file: file, category_id: categories(:one).id },
            headers: @auth_headers
        end
      end
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], "PDF"
  end

  test "bulk_create_exam rejects non-file string parameter synchronously without enqueuing" do
    GenerativeAiService.expects(:parse_pdf_to_exam).never

    assert_no_enqueued_jobs do
      assert_no_difference "Exam.count" do
        post "/ai/bulk_create_exam",
          params: { file: "not-an-uploaded-file", category_id: categories(:one).id },
          headers: @auth_headers
      end
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], "PDF"
  end

  test "bulk_create_exam rejects empty PDF file synchronously without enqueuing" do
    GenerativeAiService.expects(:parse_pdf_to_exam).never

    Tempfile.create([ "empty", ".pdf" ]) do |tmp|
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, "application/pdf")

      assert_no_enqueued_jobs do
        assert_no_difference "Exam.count" do
          post "/ai/bulk_create_exam",
            params: { file: file, category_id: categories(:one).id },
            headers: @auth_headers
        end
      end
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], "vacío"
  end

  test "bulk_create_exam rejects oversized PDF file synchronously without enqueuing" do
    GenerativeAiService.expects(:parse_pdf_to_exam).never

    Tempfile.create([ "oversized", ".pdf" ]) do |tmp|
      tmp.binmode
      tmp.write("%PDF-1.4\n")
      tmp.write("0" * GenerativeAiService::MAX_PDF_SIZE)
      tmp.flush
      file = Rack::Test::UploadedFile.new(tmp.path, "application/pdf")

      assert_no_enqueued_jobs do
        assert_no_difference "Exam.count" do
          post "/ai/bulk_create_exam",
            params: { file: file, category_id: categories(:one).id },
            headers: @auth_headers
        end
      end
    end

    assert_response :unprocessable_content
    assert_includes json_response["error"], "15 MB"
  end

  test "bulk_create_exam preserves full PDF bytes when passing attached blob to AI service" do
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
    job = post_and_poll("/ai/bulk_create_exam", params: { file: file, category_id: categories(:one).id })

    assert_equal "completed", job["status"]
    assert_equal File.binread(Rails.root.join("test/fixtures/files/test.pdf")), observed_bytes
  end
end
