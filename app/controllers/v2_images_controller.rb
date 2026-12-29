class V2ImagesController < ApplicationController
  before_action :authenticate_user!

  def bank
    # El banco de imágenes se basa en casos clínicos que tienen imágenes adjuntas.
    # with_attached_image solo hace eager-load (incluye casos sin imagen); hay que
    # filtrar por los que sí la tienen.
    base_cases = ClinicalCase.joins(:image_attachment).published
    categories = base_cases.joins(:category).distinct.order("categories.name ASC").pluck("categories.name")

    cases = base_cases

    if params[:category].present?
      cases = cases.joins(:category).where(categories: { name: params[:category] })
    end

    search_term = params[:search].to_s.strip
    if search_term.present?
      search = "%#{ActiveRecord::Base.sanitize_sql_like(search_term)}%"
      cases = cases.where("clinical_cases.name LIKE :search OR clinical_cases.tags LIKE :search", search: search)
    end

    cases = cases.includes(:category, image_attachment: :blob).paginate(pagination_params(default_per_page: 20))

    render json: {
      images: cases.map { |c|
        {
          id: "img#{c.id}",
          clinical_case_id: c.id,
          # El host de la API proviene de API_URL validada (APP_URL es el frontend).
          url: api_blob_url(c.image),
          title: c.name,
          category: c.category.name,
          tags: c.tag_list
        }
      },
      categories: categories,
      pagination: {
        current: cases.current_page,
        total: cases.total_pages,
        total_count: cases.total_entries
      }
    }
  end
end
