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
    assert_operator body.dig("pagination", "total_count"), :>=, 1
    assert_includes body["categories"], @category.name
  end

  test "bank returns sorted distinct categories for published cases with attached images only" do
    suffix = SecureRandom.hex(3)
    cat_z = Category.create!(name: "ZZZ Neumologia #{suffix}")
    cat_a = Category.create!(name: "AAA Cardiologia #{suffix}")
    cat_no_image = Category.create!(name: "MMM SinImagen #{suffix}")
    cat_pending = Category.create!(name: "MMM Pendiente #{suffix}")

    case_z1 = ClinicalCase.create!(name: "Neumonia 1 #{suffix}", category: cat_z, status: :published)
    case_z2 = ClinicalCase.create!(name: "Neumonia 2 #{suffix}", category: cat_z, status: :published)
    case_a = ClinicalCase.create!(name: "EKG #{suffix}", category: cat_a, status: :published)
    ClinicalCase.create!(name: "Caso Sin Foto #{suffix}", category: cat_no_image, status: :published)
    pending_case = ClinicalCase.create!(name: "Caso Pendiente #{suffix}", category: cat_pending, status: :pending)

    attach_png(case_z1)
    attach_png(case_z2)
    attach_png(case_a)
    attach_png(pending_case)

    get "/v2/images/bank", headers: @headers
    assert_response :success

    categories = JSON.parse(response.body)["categories"]
    assert_equal categories.sort, categories
    assert_equal categories.uniq, categories
    assert_includes categories, cat_a.name
    assert_includes categories, cat_z.name
    assert_not_includes categories, cat_no_image.name
    assert_not_includes categories, cat_pending.name
    assert_operator categories.index(cat_a.name), :<, categories.index(cat_z.name)
  end

  test "bank filters by category before pagination and keeps full categories list" do
    suffix = SecureRandom.hex(3)
    cat_cardio = Category.create!(name: "Cardiologia #{suffix}")
    cat_neumo = Category.create!(name: "Neumologia #{suffix}")

    cardio_1 = ClinicalCase.create!(name: "EKG 1 #{suffix}", category: cat_cardio, status: :published)
    cardio_2 = ClinicalCase.create!(name: "EKG 2 #{suffix}", category: cat_cardio, status: :published)
    neumo_1 = ClinicalCase.create!(name: "Torax #{suffix}", category: cat_neumo, status: :published)

    attach_png(cardio_1)
    attach_png(cardio_2)
    attach_png(neumo_1)

    get "/v2/images/bank", params: { category: cat_cardio.name, per_page: 1, page: 2 }, headers: @headers
    assert_response :success

    body = JSON.parse(response.body)
    assert_equal 1, body["images"].length
    assert_equal cat_cardio.name, body["images"].first["category"]
    assert_equal 2, body.dig("pagination", "current")
    assert_equal 2, body.dig("pagination", "total")
    assert_equal 2, body.dig("pagination", "total_count")
    assert_includes body["categories"], cat_cardio.name
    assert_includes body["categories"], cat_neumo.name
  end

  test "bank filters by search on title and tags before pagination and keeps full categories list" do
    suffix = SecureRandom.hex(3)
    cat_neumo = Category.create!(name: "Neumologia #{suffix}")
    cat_cardio = Category.create!(name: "Cardiologia #{suffix}")

    by_title = ClinicalCase.create!(name: "Neumonia lobar #{suffix}", category: cat_neumo, status: :published, tags: "torax")
    by_tag = ClinicalCase.create!(name: "Consolidacion basal #{suffix}", category: cat_neumo, status: :published, tags: "rx, neumonia-#{suffix}")
    other = ClinicalCase.create!(name: "Infarto agudo #{suffix}", category: cat_cardio, status: :published, tags: "ekg")

    attach_png(by_title)
    attach_png(by_tag)
    attach_png(other)

    get "/v2/images/bank", params: { search: suffix, per_page: 1, page: 1 }, headers: @headers
    assert_response :success

    body = JSON.parse(response.body)
    assert_equal 3, body.dig("pagination", "total_count")

    get "/v2/images/bank", params: { search: "neumonia", category: cat_neumo.name }, headers: @headers
    assert_response :success

    filtered_body = JSON.parse(response.body)
    titles = filtered_body["images"].map { |i| i["title"] }
    assert_includes titles, by_title.name
    assert_includes titles, by_tag.name
    assert_not_includes titles, other.name
    assert_equal 2, filtered_body.dig("pagination", "total_count")
    assert_includes filtered_body["categories"], cat_neumo.name
    assert_includes filtered_body["categories"], cat_cardio.name
  end

  test "bank requires authentication" do
    get "/v2/images/bank"
    assert_response :unauthorized
  end
end
