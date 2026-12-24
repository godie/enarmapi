class V2KnowledgeBaseController < ApplicationController
  before_action :authenticate_user!

  def index
    topics = Topic.includes(:articles)

    topic_filter = params[:topic].to_s.strip
    if topic_filter.present?
      topic_pattern = "%#{ActiveRecord::Base.sanitize_sql_like(topic_filter)}%"
      topics = topics.where("topics.title LIKE ?", topic_pattern)
    end

    search_term = params[:search].to_s.strip
    if search_term.present?
      search_pattern = "%#{ActiveRecord::Base.sanitize_sql_like(search_term)}%"
      topics = topics
        .left_outer_joins(:articles)
        .where(
          "topics.title LIKE :search OR articles.title LIKE :search OR articles.content LIKE :search",
          search: search_pattern
        )
        .distinct
    end

    normalized_query = search_term.present? ? normalize_search_text(search_term) : nil

    render json: {
      topics: topics.map { |t|
        articles = filter_articles_for_search(t, normalized_query)
        {
          id: "t#{t.id}",
          title: t.title,
          articles: articles.map { |a| { id: "a#{a.id}", title: a.title, has_content: a.content.present? } }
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

  private

  def filter_articles_for_search(topic, normalized_query)
    return topic.articles if normalized_query.blank?
    return topic.articles if matches_search?(topic.title, normalized_query)

    topic.articles.select do |article|
      matches_search?(article.title, normalized_query) || matches_search?(article.content, normalized_query)
    end
  end

  def matches_search?(text, normalized_query)
    return false if text.blank?

    normalize_search_text(text).include?(normalized_query)
  end

  def normalize_search_text(text)
    I18n.transliterate(text.to_s).downcase
  end
end
