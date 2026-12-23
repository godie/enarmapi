class V2KnowledgeBaseController < ApplicationController
  before_action :authenticate_user!

  def index
    topics = Topic.includes(:articles)

    if params[:topic].present?
      topics = topics.where("title LIKE ?", "%#{params[:topic]}%")
    end

    if params[:search].present?
      search = "%#{params[:search]}%"
      topics = topics.joins(:articles).where("articles.title LIKE :search OR articles.content LIKE :search", search: search).distinct
    end

    render json: {
      topics: topics.map { |t|
        {
          id: "t#{t.id}",
          title: t.title,
          articles: t.articles.map { |a| { id: "a#{a.id}", title: a.title, has_content: a.content.present? } }
        }
      }
    }
  end

  def show_article
    raw_id = params[:id].to_s.sub(/\Aa/, "")
    unless raw_id.match?(/\A\d+\z/)
      return render json: { error: "Artículo no encontrado" }, status: :not_found
    end

    article = Article.includes(:topic).find_by(id: raw_id)
    unless article
      return render json: { error: "Artículo no encontrado" }, status: :not_found
    end

    render json: {
      id: "a#{article.id}",
      title: article.title,
      content: article.content,
      topic_title: article.topic&.title,
      updated_at: article.updated_at
    }
  end
end
