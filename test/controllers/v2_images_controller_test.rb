require "test_helper"

class V2ImagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email: "images-#{SecureRandom.hex(4)}@example.com", password: "password123", username: "img#{SecureRandom.hex(3)}")
    @headers = { "Authorization" => "Bearer #{JsonWebToken.encode(user_id: @user.id)}" }
    @category = Category.create!(name: "Images Cat #{SecureRandom.hex(3)}")
  end

  def attach_png(clinical_case)
    clinical_case.image.attach(io: StringIO.new("PNGDATA"), filename: "img.png", content_type: "image/png")
  end

  test "bank only returns cases with an attached image" do
    with_image = ClinicalCase.create!(name: "ConImagen", category: @category, status: :published)
    attach_png(with_image)
    ClinicalCase.create!(name: "SinImagen", category: @category, status: :published)

    get "/v2/images/bank", headers: @headers
    assert_response :success

    titles = JSON.parse(response.body)["images"].map { |i| i["title"] }
    assert_includes titles, "ConImagen"
    assert_not_includes titles, "SinImagen", "cases without an image must not appear"
  end

  test "bank returns a usable url for cases with an image" do
    with_image = ClinicalCase.create!(name: "ConImagen", category: @category, status: :published)
    attach_png(with_image)

    get "/v2/images/bank", headers: @headers
    assert_response :success

    image = JSON.parse(response.body)["images"].find { |i| i["title"] == "ConImagen" }
    assert_not_nil image
    assert_equal with_image.id, image["clinical_case_id"]
    assert_not_nil image["url"], "url must not be null when the case has an image"
    assert_match %r{\Ahttps?://}, image["url"]
  end

  test "bank returns clinical_case_id and pagination metadata" do
    with_image = ClinicalCase.create!(name: "CasoConId", category: @category, status: :published)
    attach_png(with_image)

    get "/v2/images/bank", headers: @headers
    assert_response :success

    body = JSON.parse(response.body)
    image = body["images"].find { |i| i["title"] == "CasoConId" }
    assert_not_nil image
    assert_equal "img#{with_image.id}", image["id"]
    assert_equal with_image.id, image["clinical_case_id"]
    assert_equal 1, body.dig("pagination", "current")
    assert_operator body.dig("pagination", "total"), :>=, 1
  end

  test "bank requires authentication" do
    get "/v2/images/bank"
    assert_response :unauthorized
  end
end
