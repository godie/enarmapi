# test/services/generative_ai_service_test.rb
require "test_helper"
require "json" # Needed for JSON.parse

class GenerativeAiServiceTest < ActiveSupport::TestCase
  teardown do
    @prev_key.nil? ? ENV.delete("GOOGLE_API_KEY") : ENV["GOOGLE_API_KEY"] = @prev_key
  end

  # This setup block runs before each test
  setup do
    # Clave sintetica solo para stubear el cliente (sin llamadas de red).
    @prev_key = ENV["GOOGLE_API_KEY"]
    ENV["GOOGLE_API_KEY"] = "synthetic-test-key"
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
        { "text": "Paris", "is_correct": false },
        { "text": "Rome", "is_correct": false }
      ]
    }.to_json # Ensure it's a JSON string

    # Set the expectation for @mock_response.content to return the JSON string
    @mock_response.expect :content, expected_api_response_content

    # Set the expectation for @mock_gemini_client.generate_content
    # It should be called once with any arguments, and return our mock_response.
    @mock_gemini_client.expect :generate_content, @mock_response, [ { contents: { role: "user", parts: { text: "Generate a multiple choice question with 4 answers based on the following prompt: #{prompt}. The response should be a JSON object with the following structure: {\"question\": \"...\", \"answers\": [{\"text\": \"...\", \"is_correct\": false}, ...]}" } } } ]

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
            { "text": "Migraña con aura", "is_correct": false },
            { "text": "Cefalea tensional", "is_correct": false },
            { "text": "Neuralgia del trigémino", "is_correct": false }
          ]
        },
        {
          "text": "¿Qué tratamiento agudo sería el más adecuado inicialmente?",
          "answers": [
            { "text": "Antibióticos", "is_correct": false },
            { "text": "Paracetamol solo", "is_correct": false },
            { "text": "Triptán oral y AINE", "is_correct": false },
            { "text": "Anticoagulantes", "is_correct": false }
          ]
        },
        {
          "text": "¿Qué factor precipitante común debería investigarse en este paciente?",
          "answers": [
            { "text": "Consumo excesivo de alcohol", "is_correct": false },
            { "text": "Estrés", "is_correct": false },
            { "text": "Ejercicio vigoroso", "is_correct": false },
            { "text": "Exposición solar prolongada", "is_correct": false }
          ]
        }
      ]
    }.to_json # Ensure it's a JSON string

    # Set the expectation for @mock_response.content to return the JSON string
    @mock_response.expect :content, expected_api_response_content

    # Set the expectation for @mock_gemini_client.generate_content
    @mock_gemini_client.expect :generate_content, @mock_response, [ { contents: { role: "user", parts: { text: "Generate a clinical case with a name, a description, and 3 multiple choice questions with 4 answers each based on the following prompt: #{prompt}. The response should be a JSON object with the following structure: {\"name\": \"...\", \"description\": \"...\", \"questions\": [{\"text\": \"...\", \"answers\": [{\"text\": \"...\", \"is_correct\": false}, ...]}, ...]}" } } } ]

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

  test "parse_pdf_to_exam raises InvalidFile for non-IO input without calling Gemini" do
    GenerativeAiService.expects(:client).never

    assert_raises(GenerativeAiService::InvalidFile) do
      GenerativeAiService.parse_pdf_to_exam("not-an-io")
    end
  end

  test "parse_pdf_to_exam raises InvalidFile for empty IO without calling Gemini" do
    GenerativeAiService.expects(:client).never

    assert_raises(GenerativeAiService::InvalidFile) do
      GenerativeAiService.parse_pdf_to_exam(StringIO.new(""))
    end
  end

  test "parse_pdf_to_exam raises InvalidFile when file size exceeds MAX_PDF_SIZE without reading" do
    GenerativeAiService.expects(:client).never

    oversized_file = Object.new
    oversized_file.define_singleton_method(:size) { GenerativeAiService::MAX_PDF_SIZE + 1 }
    oversized_file.define_singleton_method(:read) { |*_args| raise "should not read oversized file" }

    assert_raises(GenerativeAiService::InvalidFile) do
      GenerativeAiService.parse_pdf_to_exam(oversized_file)
    end
  end

  test "parse_pdf_to_exam enforces bounded read when size is unavailable" do
    GenerativeAiService.expects(:client).never

    requested_limit = nil
    streaming_file = Object.new
    streaming_file.define_singleton_method(:read) do |limit = nil|
      requested_limit = limit
      "a" * (GenerativeAiService::MAX_PDF_SIZE + 1)
    end

    assert_raises(GenerativeAiService::InvalidFile) do
      GenerativeAiService.parse_pdf_to_exam(streaming_file)
    end

    assert_equal GenerativeAiService::MAX_PDF_SIZE + 1, requested_limit
  end

  test "parse_pdf_to_exam rewinds IO before encoding to Base64" do
    pdf_bytes = "%PDF-1.4\nhello"
    io = StringIO.new(pdf_bytes)
    io.read(5) # simulate prior inspection leaving offset > 0

    captured_payload = nil
    fake_response = Struct.new(:content).new('{"exam_name":"Test","standalone_questions":[]}')
    fake_client = Object.new
    fake_client.define_singleton_method(:generate_content) do |payload|
      captured_payload = payload
      fake_response
    end

    GenerativeAiService.stubs(:client).returns(fake_client)

    result = GenerativeAiService.parse_pdf_to_exam(io)

    assert_equal "Test", result["exam_name"]
    inline_data = captured_payload.dig(:contents, :parts, 1, :inline_data)
    assert_equal "application/pdf", inline_data[:mime_type]
    assert_equal Base64.strict_encode64(pdf_bytes), inline_data[:data]
  end

  test "generate_question and generate_clinical_case force is_correct false even if the model returns true" do
    question_json = { "question" => "Q", "answers" => [
      { "text" => "A", "is_correct" => true }, { "text" => "B", "is_correct" => true }
    ] }
    case_json = { "name" => "Caso", "questions" => [
      { "text" => "Q1", "answers" => [ { "text" => "A", "is_correct" => true } ] }
    ] }

    GenerativeAiService.stubs(:generate_json).returns(question_json)
    result = GenerativeAiService.generate_question("sintetico")
    assert result["answers"].none? { |a| a["is_correct"] }

    GenerativeAiService.stubs(:generate_json).returns(case_json)
    result = GenerativeAiService.generate_clinical_case("sintetico")
    assert result["questions"].first["answers"].none? { |a| a["is_correct"] }
  end

  test "client passes explicit Faraday open and read timeouts to Gemini.new" do
    captured_config = nil
    fake_client = Object.new

    Gemini.stub(:new, ->(config) { captured_config = config; fake_client }) do
      client = GenerativeAiService.client(model: "gemini-1.5-flash", api_key: "synthetic-key")
      assert_equal fake_client, client
    end

    request_opts = captured_config.dig(:options, :connection, :request)
    assert_equal GenerativeAiService::DEFAULT_OPEN_TIMEOUT, request_opts[:open_timeout]
    assert_equal GenerativeAiService::DEFAULT_READ_TIMEOUT, request_opts[:read_timeout]
    assert_equal GenerativeAiService::DEFAULT_READ_TIMEOUT, request_opts[:timeout]

    Gemini.stub(:new, ->(config) { captured_config = config; fake_client }) do
      GenerativeAiService.client(
        model: "gemini-1.5-flash",
        api_key: "synthetic-key",
        open_timeout: 5,
        read_timeout: 8
      )
    end

    custom_opts = captured_config.dig(:options, :connection, :request)
    assert_equal 5, custom_opts[:open_timeout]
    assert_equal 8, custom_opts[:read_timeout]
    assert_equal 8, custom_opts[:timeout]
  end
end
