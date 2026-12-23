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
