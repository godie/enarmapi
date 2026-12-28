require "test_helper"

class StructuredErrorResponsesTest < ActionDispatch::IntegrationTest
  fixtures :categories, :users

  setup do
    @admin = users(:admin)
    @admin_headers = admin_auth_headers(@admin)
  end

  test "ParameterMissing returns structured error_code and Spanish error without parameter names" do
    post categories_url, params: { current_password: "password" }, headers: @admin_headers, as: :json
    assert_response :bad_request

    json = JSON.parse(response.body)
    assert_equal "parameter_missing", json["error_code"]
    assert_equal "Faltan datos requeridos en la solicitud.", json["error"]
    assert_not_includes json["error"], "param is missing"
    assert_not_includes json["error"], "category"
  end

  test "RecordNotFound returns structured error_code and Spanish error without model names" do
    get category_url(999999), headers: @admin_headers, as: :json
    assert_response :not_found

    json = JSON.parse(response.body)
    assert_equal "record_not_found", json["error_code"]
    assert_equal "No se encontró el recurso solicitado.", json["error"]
    assert_not_includes json["error"], "Couldn't find"
    assert_not_includes json["error"], "Category"
  end

  test "invalid login returns structured error_code and Spanish error" do
    post "/users/login", params: { email: "noexiste@example.com", password: "wrong" }, as: :json
    assert_response :unauthorized

    json = JSON.parse(response.body)
    assert_equal "invalid_credentials", json["error_code"]
    assert_equal "Credenciales inválidas", json["error"]
  end

  test "google_login without token returns structured error_code without parameter names" do
    post "/users/google_login", params: {}, as: :json
    assert_response :bad_request

    json = JSON.parse(response.body)
    assert_equal "google_token_required", json["error_code"]
    assert_not_includes json["error"], "google_id_token"
    assert_not_includes json["error"], "id_token"
  end

  test "ValueTooLong returns structured validation_failed error_code with 422 status" do
    Category.any_instance.stubs(:save).raises(ActiveRecord::ValueTooLong.new("Data too long for column 'name'"))

    post categories_url,
      params: { category: { name: "Cardiología" }, current_password: "password" },
      headers: @admin_headers,
      as: :json

    assert_response :unprocessable_content

    json = JSON.parse(response.body)
    assert_equal "validation_failed", json["error_code"]
    assert_equal "Uno de los campos excede la longitud máxima permitida.", json["error"]
    assert_not_includes json["error"], "Data too long"
    assert_not_includes json["error"], "column"
  end
end
