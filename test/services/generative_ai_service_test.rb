# test/services/generative_ai_service_test.rb
require "test_helper"
require "json" # Needed for JSON.parse

class GenerativeAiServiceTest < ActiveSupport::TestCase
  # This setup block runs before each test
  setup do
    # El servicio exige GOOGLE_API_KEY configurada.
    GenerativeAiService.stubs(:configured?).returns(true)

    # Define a mock client object that responds to generate_content
    @mock_gemini_client = Minitest::Mock.new

    # Define a mock response object that responds to .content
    @mock_response = Minitest::Mock.new

    # Stub Gemini.new to return our mock client
    # This ensures that whenever GenerativeAiService calls Gemini.new,
    # it gets our controlled mock object instead of a real Gemini client.
    Gemini.stub(:new, @mock_gemini_client) do
      # This block is where the actual test code will run,
      # with Gemini.new effectively stubbed.
      # However, we need to pass the stub into a block to ensure it's active.
      # For testing class methods that instantiate a client internally,
      # we structure the stub call around the method call itself or the setup.
    end
  end

  # Test for `generate_question`
  test "should generate a question in the correct JSON format" do
    prompt = "What is the capital of France?"

    # Define the expected JSON response from the Gemini API
    # This is what your mock_response.content should return
    expected_api_response_content = {
      "question": "What is the capital of France?",
      "answers": [
        { "text": "Berlin", "is_correct": false },
        { "text": "Madrid", "is_correct": false },
        { "text": "Paris", "is_correct": true },
        { "text": "Rome", "is_correct": false }
      ]
    }.to_json # Ensure it's a JSON string

    # Set the expectation for @mock_response.content to return the JSON string
    @mock_response.expect :content, expected_api_response_content

    # Set the expectation for @mock_gemini_client.generate_content
    # It should be called once with any arguments, and return our mock_response.
    @mock_gemini_client.expect :generate_content, @mock_response, [ { contents: { role: "user", parts: { text: "Generate a multiple choice question with 4 answers based on the following prompt: #{prompt}. The response should be a JSON object with the following structure: {\"question\": \"...\", \"answers\": [{\"text\": \"...\", \"is_correct\": boolean}, ...]}" } } } ]

    # Now, stub Gemini.new around the service call
    # This ensures that `Gemini.new` returns our `@mock_gemini_client`
    # and that client's `generate_content` returns `@mock_response`.
    Gemini.stub(:new, @mock_gemini_client) do
      actual_response = GenerativeAiService.generate_question(prompt)

      # Assert that the service's output matches the expected parsed JSON
      expected_parsed_response = JSON.parse(expected_api_response_content)
      assert_equal expected_parsed_response, actual_response
    end

    # Verify that all expectations on the mocks were met
    @mock_gemini_client.verify
    @mock_response.verify
  end

  # Test for `generate_clinical_case`
  test "should generate a clinical case in the correct JSON format" do
    prompt = "A patient presenting with severe headache and blurred vision."

    # Define the expected JSON response from the Gemini API for a clinical case
    expected_api_response_content = {
      "name": "Caso de Migraña con Aura",
      "description": "Paciente de 35 años que acude a urgencias por cefalea intensa hemicraneal derecha, pulsátil, acompañada de fotofobia, fonofobia y náuseas. Precede al dolor una alteración visual con zigzag luminoso de 15 minutos de duración.",
      "questions": [
        {
          "text": "¿Cuál es el diagnóstico más probable basado en la descripción?",
          "answers": [
            { "text": "Accidente Cerebrovascular", "is_correct": false },
            { "text": "Migraña con aura", "is_correct": true },
            { "text": "Cefalea tensional", "is_correct": false },
            { "text": "Neuralgia del trigémino", "is_correct": false }
          ]
        },
        {
          "text": "¿Qué tratamiento agudo sería el más adecuado inicialmente?",
          "answers": [
            { "text": "Antibióticos", "is_correct": false },
            { "text": "Paracetamol solo", "is_correct": false },
            { "text": "Triptán oral y AINE", "is_correct": true },
            { "text": "Anticoagulantes", "is_correct": false }
          ]
        },
        {
          "text": "¿Qué factor precipitante común debería investigarse en este paciente?",
          "answers": [
            { "text": "Consumo excesivo de alcohol", "is_correct": false },
            { "text": "Estrés", "is_correct": true },
            { "text": "Ejercicio vigoroso", "is_correct": false },
            { "text": "Exposición solar prolongada", "is_correct": false }
          ]
        }
      ]
    }.to_json # Ensure it's a JSON string

    # Set the expectation for @mock_response.content to return the JSON string
    @mock_response.expect :content, expected_api_response_content

    # Set the expectation for @mock_gemini_client.generate_content
    @mock_gemini_client.expect :generate_content, @mock_response, [ { contents: { role: "user", parts: { text: "Generate a clinical case with a name, a description, and 3 multiple choice questions with 4 answers each based on the following prompt: #{prompt}. The response should be a JSON object with the following structure: {\"name\": \"...\", \"description\": \"...\", \"questions\": [{\"text\": \"...\", \"answers\": [{\"text\": \"...\", \"is_correct\": boolean}, ...]}, ...]}" } } } ]

    Gemini.stub(:new, @mock_gemini_client) do
      actual_response = GenerativeAiService.generate_clinical_case(prompt)

      # Assert that the service's output matches the expected parsed JSON
      expected_parsed_response = JSON.parse(expected_api_response_content)
      assert_equal expected_parsed_response, actual_response
    end

    # Verify that all expectations on the mocks were met
    @mock_gemini_client.verify
    @mock_response.verify
  end

  test "the PDF prompt asks for the answer key and a key_status" do
    captured = nil
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |args|
      captured = args
      Struct.new(:content).new('{"exam_name":"synthetic"}')
    end
    GenerativeAiService.stubs(:client).returns(fake_client)

    GenerativeAiService.parse_pdf_to_exam(StringIO.new("%PDF-1.4 synthetic"))

    prompt = captured[:contents][:parts][0][:text]
    assert_includes prompt, "key_status"
    assert_includes prompt, "answer_key_text"
    assert_includes prompt, "key_ref"
    assert_includes prompt, "clave de respuestas"
    assert_includes prompt, "[IMAGEN:"
    refute_includes prompt, "Todas las respuestas deben tener el campo 'is_correct' en false"
  end

  test "parse_pdf_to_exam returns the literal key text from a synthetic document" do
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |_args|
      Struct.new(:content).new(
        { "exam_name" => "Synthetic", "answer_key_text" => "1. B\n2. A, C" }.to_json
      )
    end
    GenerativeAiService.stubs(:client).returns(fake_client)

    parsed = GenerativeAiService.parse_pdf_to_exam(StringIO.new("%PDF-1.4 1. B 2. A, C"))

    assert_equal "1. B\n2. A, C", parsed["answer_key_text"]

    # Correlacion numero/letra de la clave con la pregunta sintetica.
    q1 = { "key_ref" => "1", "key_status" => "found",
           "answers" => [ { "text" => "A", "is_correct" => false },
                          { "text" => "B", "is_correct" => true } ] }
    q2 = { "key_ref" => "2", "key_status" => "found",
           "answers" => [ { "text" => "A", "is_correct" => true },
                          { "text" => "B", "is_correct" => false },
                          { "text" => "C", "is_correct" => true } ] }
    assert_equal [ 1 ], AnswerKeyResolver.resolve(q1, parsed["answer_key_text"])[:correct_indices]
    assert_equal [ 0, 2 ], AnswerKeyResolver.resolve(q2, parsed["answer_key_text"])[:correct_indices]
  end

  test "provider errors log only a fixed label, never the exception message" do
    marker = "SENSITIVE-SYNTHETIC-MARKER-9F3"
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |_args|
      raise StandardError, "provider said: #{marker}"
    end
    GenerativeAiService.stubs(:client).returns(fake_client)
    logged = []
    Rails.logger.stubs(:error).with { |message| logged << message.to_s; true }

    error = assert_raises(GenerativeAiService::ParseFailed) do
      GenerativeAiService.parse_pdf_to_exam(StringIO.new("%PDF-1.4 synthetic"))
    end

    assert_equal GenerativeAiService::PARSE_ERROR_MESSAGE, error.message
    assert_equal 1, logged.size
    assert_includes logged.first, "PDF parse failed"
    refute_includes logged.join, marker
  end
end
