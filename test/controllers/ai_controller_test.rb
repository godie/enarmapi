require "test_helper"

class AiControllerTest < ActionDispatch::IntegrationTest
  include AuthenticationHelpers
  fixtures :users, :categories

  setup do
    @auth_headers = admin_auth_headers(users(:admin))
    # El servicio de IA requiere GOOGLE_API_KEY; sin ella los endpoints
    # responden 503 con un mensaje de "no disponible".
    GenerativeAiService.stubs(:configured?).returns(true)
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
              "text" => "Q1",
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
          "text" => "Q2",
          "answers" => [
            { "text" => "A3", "is_correct" => false }
          ]
        }
      ]
    }

    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(fake_parsed_data)

    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    assert_difference "Exam.count", 1 do
      assert_difference "ClinicalCase.count", 1 do
        assert_difference "Question.count", 2 do
          assert_difference "Answer.count", 3 do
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
  end

  test "bulk create exam marks key answers correct and flags questions without a key" do
    category = categories(:one)
    fake_parsed_data = {
      "exam_name" => "Synthetic Exam",
      "clinical_cases" => [
        {
          "name" => "Synthetic Case", "description" => "Synthetic description",
          "questions" => [
            {
              "text" => "Q-found", "key_status" => "found",
              "answers" => [
                { "text" => "A", "is_correct" => false },
                { "text" => "B", "is_correct" => true },
                { "text" => "C", "is_correct" => false }
              ]
            },
            {
              "text" => "Q-ambiguous", "key_status" => "ambiguous",
              "answers" => [ { "text" => "A", "is_correct" => true } ]
            }
          ]
        }
      ],
      "standalone_questions" => [
        {
          "text" => "Q-missing", "key_status" => "missing",
          "answers" => [ { "text" => "A", "is_correct" => true } ]
        },
        {
          "text" => "Q-inconsistent", "key_status" => "found",
          "answers" => [ { "text" => "A", "is_correct" => false } ]
        }
      ]
    }
    GenerativeAiService.stubs(:parse_pdf_to_exam).returns(fake_parsed_data)
    file = fixture_file_upload("test/fixtures/files/test.pdf", "application/pdf")

    post "/ai/bulk_create_exam", params: { file: file, category_id: category.id }, headers: @auth_headers
    assert_response :created

    questions = Question.where(text: [ "Q-found", "Q-ambiguous", "Q-missing", "Q-inconsistent" ])
    assert_equal 4, questions.count

    found = questions.find_by!(text: "Q-found")
    assert_not found.needs_review
    assert_equal [ "B" ], found.answers.where(is_correct: true).pluck(:text)

    questions.where.not(id: found.id).each do |q|
      assert q.needs_review, "#{q.text} debe quedar pendiente de revision"
      assert_empty q.answers.where(is_correct: true), "#{q.text} no debe adivinar respuesta"
    end

    assert_equal 3, JSON.parse(@response.body).dig("warnings", "needs_review_questions")
  end

  test "returns 503 when the AI service is not configured" do
    GenerativeAiService.stubs(:configured?).returns(false)

    post "/ai/generate_question", params: { prompt: "test" }, headers: @auth_headers

    assert_response :service_unavailable
    assert_equal false, json_response["available"]
  end
end
