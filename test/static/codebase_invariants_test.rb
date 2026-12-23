require "test_helper"

# Guardrails estaticos y contratos basicos del codigo (sin credenciales ni red).
class CodebaseInvariantsTest < ActiveSupport::TestCase
  fixtures :categories

  APP_ROOT = Rails.root.join("app")
  # Unico controlador con rate_limit publico por diseno (reseteo de contrasena).
  PUBLIC_RATE_LIMITED_CONTROLLERS = %w[PasswordResetsController].freeze
  RATE_LIMIT_CALLBACK_FILE = "action_controller/metal/rate_limiting.rb"
  SENSITIVE_KEY_PARAM = /params\[:(?:email|token|[\w_]*(?:token|access_token))\]/
  DIGEST_CALL = /(?:digest_identifier|PasswordResetToken\.digest|Digest::SHA256\.hexdigest)/

  def app_sources
    Dir.glob(APP_ROOT.join("**", "*.rb")).sort
  end

  # Bloque de texto de cada declaracion `rate_limit to:`, hasta la siguiente
  # declaracion o la primera definicion de accion.
  def rate_limit_blocks(source)
    chunks = source.split(/(?=^\s*rate_limit\s+to:)/)
    chunks.select { |chunk| chunk.match?(/^\s*rate_limit\s+to:/) }
          .map { |chunk| chunk.split(/^\s*def\s/).first }
  end

  def rate_limit_callback?(callback)
    callback.filter.is_a?(Proc) &&
      callback.filter.source_location&.first.to_s.include?(RATE_LIMIT_CALLBACK_FILE)
  end

  test "los controladores usan :unprocessable_content" do
    app_sources.each do |path|
      assert_no_match(/:unprocessable_entity/, File.read(path), "estado obsoleto en #{path}")
    end
  end

  test "las claves de rate_limit nunca usan email ni tokens sin hash" do
    # Verifica que el detector distingue una clave cruda de una hasheada.
    raw = "  rate_limit to: 5, by: -> { params[:email] }, with: RATE_LIMIT_RESPONSE\n"
    hashed = raw.sub("params[:email]", "ApplicationController.digest_identifier(params[:email])")
    assert_match(SENSITIVE_KEY_PARAM, rate_limit_blocks(raw).first)
    assert_no_match(DIGEST_CALL, rate_limit_blocks(raw).first)
    assert_match(DIGEST_CALL, rate_limit_blocks(hashed).first)

    app_sources.each do |path|
      rate_limit_blocks(File.read(path)).each_with_index do |block, index|
        next unless block.match?(SENSITIVE_KEY_PARAM)

        assert_match(DIGEST_CALL, block, "clave sin hash en #{path} (rate_limit ##{index + 1})")
      end
    end
  end

  test "rate_limit se declara despues de la autenticacion salvo en el flujo publico" do
    Rails.application.eager_load!
    controllers = ApplicationController.descendants.select { |c| c.name && !c.name.include?("::") }
    limited = controllers.select { |c| c._process_action_callbacks.any? { |cb| rate_limit_callback?(cb) } }
    assert_operator limited.size, :>=, 8, "no se encontraron los controladores con rate_limit"

    limited.each do |controller|
      callbacks = controller._process_action_callbacks.select { |cb| cb.kind == :before }
      limit_index = callbacks.index { |cb| rate_limit_callback?(cb) }
      auth_index = callbacks.index { |cb| %i[authenticate_user! authenticate_admin!].include?(cb.filter) }

      if PUBLIC_RATE_LIMITED_CONTROLLERS.include?(controller.name)
        assert_nil auth_index, "#{controller.name} es publico por diseno"
      else
        assert_not_nil auth_index, "#{controller.name} aplica rate_limit sin autenticar"
        assert_operator auth_index, :<, limit_index,
                        "#{controller.name} declara rate_limit antes de authenticate_user!/authenticate_admin!"
      end
    end
  end

  test "la normalizacion de salida de IA nunca fija is_correct en true" do
    parsed = {
      "answers" => [ { "text" => "A", "is_correct" => true } ],
      "questions" => [ { "answers" => [ { "text" => "B", "is_correct" => true } ] } ]
    }
    normalized = GenerativeAiService.send(:normalize_generated_answers, parsed)

    assert_equal false, normalized["answers"].first["is_correct"]
    assert_equal false, normalized["questions"].first["answers"].first["is_correct"]
  end

  test "Answer rechaza fijar la clave en una pregunta importada pendiente" do
    question = Question.create!(text: "Contrato de clave", category: categories(:one),
                                needs_review: true, key_confirmation_required: true)
    answer = question.answers.build(text: "Opcion A", is_correct: true)

    assert_not answer.valid?
    assert_includes answer.errors[:is_correct], "no se puede fijar en una pregunta pendiente de revisión"
  end
end
