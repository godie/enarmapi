require "test_helper"

# El texto libre de los endpoints de IA no debe quedar en los logs (#223).
class FilterParameterLoggingTest < ActiveSupport::TestCase
  test "prompt, topic and api_key are filtered from logged parameters" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    params = ActiveSupport::HashWithIndifferentAccess.new(
      prompt: "DATOS-CLINICOS-SINTETICOS", topic: "TEMA-SINTETICO",
      api_key: "CLAVE-SINTETICA", other: "visible"
    )
    result = filter.filter(params)

    assert_equal "[FILTERED]", result["prompt"]
    assert_equal "[FILTERED]", result["topic"]
    assert_equal "[FILTERED]", result["api_key"]
    assert_equal "visible", result["other"]
  end
end
