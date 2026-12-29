require "test_helper"

class V2KnowledgeBaseControllerTest < ActionDispatch::IntegrationTest
  fixtures :users

  setup do
    @user = users(:player_one)
    @topic = Topic.create!(title: "Endocrinología")
    @article_with_content = Article.create!(
      topic: @topic,
      title: "GPC: Diabetes Mellitus Tipo 2",
      content: "## Criterios diagnósticos\n- HbA1c >= 6.5%"
    )
    @article_blank = Article.create!(
      topic: @topic,
      title: "Algoritmo: Cetoacidosis Diabética",
      content: ""
    )
  end

  test "index returns topics with article has_content flags" do
    get "/v2/knowledge-base", headers: player_auth_headers(@user)

    assert_response :success
    topic_json = json_response["topics"].find { |t| t["id"] == "t#{@topic.id}" }
    assert_not_nil topic_json
    assert_equal "Endocrinología", topic_json["title"]

    with_content = topic_json["articles"].find { |a| a["id"] == "a#{@article_with_content.id}" }
    blank = topic_json["articles"].find { |a| a["id"] == "a#{@article_blank.id}" }
    assert_equal true, with_content["has_content"]
    assert_equal false, blank["has_content"]
  end

  test "index search matches article content and filters out non-matching sibling articles" do
    other_topic = Topic.create!(title: "Medicina Interna")
    other_article = Article.create!(
      topic: other_topic,
      title: "Tamizaje de Síndrome Metabólico",
      content: "Solicitar HbA1c y perfil lipídico en pacientes con factores de riesgo."
    )
    Article.create!(
      topic: other_topic,
      title: "Manejo de Neumonía Adquirida en la Comunidad",
      content: "Escala CURB-65 para estratificación."
    )

    get "/v2/knowledge-base", params: { search: "HbA1c" }, headers: player_auth_headers(@user)

    assert_response :success
    returned_topics = json_response["topics"]
    assert_equal [ "t#{@topic.id}", "t#{other_topic.id}" ].sort, returned_topics.map { |t| t["id"] }.sort

    endo = returned_topics.find { |t| t["id"] == "t#{@topic.id}" }
    assert_equal [ "a#{@article_with_content.id}" ], endo["articles"].map { |a| a["id"] }
    assert_equal true, endo["articles"].first["has_content"]

    med = returned_topics.find { |t| t["id"] == "t#{other_topic.id}" }
    assert_equal [ "a#{other_article.id}" ], med["articles"].map { |a| a["id"] }
  end

  test "index search matching topic title returns topic and all its articles including empty topics" do
    empty_topic = Topic.create!(title: "Pediatría Preventiva")

    get "/v2/knowledge-base", params: { search: "Endocrinología" }, headers: player_auth_headers(@user)

    assert_response :success
    endo = json_response["topics"].find { |t| t["id"] == "t#{@topic.id}" }
    assert_not_nil endo
    assert_equal [ "a#{@article_with_content.id}", "a#{@article_blank.id}" ].sort, endo["articles"].map { |a| a["id"] }.sort

    get "/v2/knowledge-base", params: { search: "Pediatría" }, headers: player_auth_headers(@user)

    assert_response :success
    ped = json_response["topics"].find { |t| t["id"] == "t#{empty_topic.id}" }
    assert_not_nil ped
    assert_equal [], ped["articles"]
  end

  test "index search escapes SQL LIKE wildcards" do
    get "/v2/knowledge-base", params: { search: "%" }, headers: player_auth_headers(@user)

    assert_response :success
    # Only @article_with_content contains a literal '%' ("HbA1c >= 6.5%"), not @article_blank
    endo = json_response["topics"].find { |t| t["id"] == "t#{@topic.id}" }
    assert_not_nil endo
    assert_equal [ "a#{@article_with_content.id}" ], endo["articles"].map { |a| a["id"] }

    get "/v2/knowledge-base", params: { search: "___" }, headers: player_auth_headers(@user)

    assert_response :success
    assert_equal [], json_response["topics"]
  end

  test "show_article returns article details using prefixed id" do
    get "/v2/knowledge-base/articles/a#{@article_with_content.id}", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal "a#{@article_with_content.id}", json_response["id"]
    assert_equal "GPC: Diabetes Mellitus Tipo 2", json_response["title"]
    assert_equal "## Criterios diagnósticos\n- HbA1c >= 6.5%", json_response["content"]
    assert_equal "Endocrinología", json_response["topic_title"]
    assert_not_nil json_response["updated_at"]
  end

  test "show_article accepts numeric id and returns blank content cleanly" do
    get "/v2/knowledge-base/articles/#{@article_blank.id}", headers: player_auth_headers(@user)

    assert_response :success
    assert_equal "a#{@article_blank.id}", json_response["id"]
    assert_equal "", json_response["content"]
    assert_equal "Endocrinología", json_response["topic_title"]
  end

  test "show_article returns 404 for nonexistent or invalid id" do
    get "/v2/knowledge-base/articles/a999999", headers: player_auth_headers(@user)
    assert_response :not_found

    get "/v2/knowledge-base/articles/invalid-id", headers: player_auth_headers(@user)
    assert_response :not_found
  end

  test "show_article requires authentication" do
    get "/v2/knowledge-base/articles/a#{@article_with_content.id}"

    assert_response :unauthorized
  end
end
