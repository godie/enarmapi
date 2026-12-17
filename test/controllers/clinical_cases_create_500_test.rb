require "test_helper"

# Regresion: crear un caso clinico con preguntas y respuestas anidadas debe
# responder 201 aunque la generacion de URL absoluta (el header Location) no
# pueda resolverse, p.ej. detras de un proxy con un Host raro. Antes, el caso y
# sus preguntas quedaban guardados y la respuesta reventaba con 500.
class ClinicalCasesCreate500Test < ActionDispatch::IntegrationTest
  fixtures :users, :categories

  setup do
    @admin_headers = admin_auth_headers(users(:admin))
    @player_headers = admin_auth_headers(users(:user_one))
    @category = categories(:one)
  end

  def payload(name)
    {
      clinical_case: {
        name: name,
        status: "pending",
        category_id: @category.id,
        questions_attributes: [
          { text: "q1", answers_attributes: [
            { text: "a1", is_correct: true, description: "d" },
            { text: "a2", is_correct: false, description: "" }
          ] }
        ]
      }
    }
  end

  test "admin creates a case with nested questions and answers" do
    assert_difference("ClinicalCase.count", 1) do
      assert_difference("Question.count", 1) do
        assert_difference("Answer.count", 2) do
          post clinical_cases_url, params: payload("Caso admin"), headers: @admin_headers, as: :json
        end
      end
    end
    assert_response :created, response.body
  end

  test "player creates a case with nested questions and answers" do
    assert_difference("ClinicalCase.count", 1) do
      post clinical_cases_url, params: payload("Caso player"), headers: @player_headers, as: :json
    end
    assert_response :created, response.body
  end

  test "create responds 201 and persists even if absolute url generation raises" do
    # Simula la URL absoluta del header Location fallando (host no resoluble).
    # El registro ya esta guardado, asi que la respuesta NO debe romperse.
    with_broken_absolute_url_for do
      assert_difference("ClinicalCase.count", 1) do
        post clinical_cases_url, params: payload("Caso sin host"), headers: @admin_headers, as: :json
      end
    end

    assert_response :created, response.body
    created = ClinicalCase.find_by(name: "Caso sin host")
    assert_not_nil created, "el caso debe quedar guardado"
    assert_equal 1, created.questions.count, "las preguntas deben quedar guardadas"
  end

  test "the Location header does not depend on the host" do
    post clinical_cases_url, params: payload("Caso location"), headers: @admin_headers, as: :json
    assert_response :created, response.body

    location = response.headers["Location"]
    assert_not_nil location
    assert location.start_with?("/"), "Location debe ser una ruta relativa, sin host: #{location.inspect}"
  end

  private

  # Hace que url_for(<modelo>) reviente, como cuando no se puede resolver el
  # host absoluto. El resto de la generacion de URLs queda intacta.
  def with_broken_absolute_url_for
    ApplicationController.class_eval do
      alias_method :__orig_url_for, :url_for unless method_defined?(:__orig_url_for)
      define_method(:url_for) do |options = nil|
        if options.is_a?(ActiveRecord::Base)
          raise ActionController::UrlGenerationError, "Missing host to link to!"
        end

        __orig_url_for(options)
      end
    end
    yield
  ensure
    ApplicationController.class_eval do
      if method_defined?(:__orig_url_for)
        alias_method :url_for, :__orig_url_for
        remove_method :__orig_url_for
      end
    end
  end
end
