class V2ImagesController < ApplicationController
  before_action :authenticate_user!

  def bank
    # El banco de imágenes se basa en casos clínicos que tienen imágenes adjuntas.
    # with_attached_image solo hace eager-load (incluye casos sin imagen); hay que
    # filtrar por los que sí la tienen.
    cases = ClinicalCase.joins(:image_attachment).published

    if params[:category].present?
      cases = cases.joins(:category).where(categories: { name: params[:category] })
    end

    if params[:search].present?
      search = "%#{params[:search]}%"
      cases = cases.where("clinical_cases.name LIKE :search OR clinical_cases.tags LIKE :search", search: search)
    end

    cases = cases.paginate(pagination_params(default_per_page: 20))

    render json: {
      images: cases.map { |c|
        {
          id: "img#{c.id}",
          # El host de la API es el de la propia peticion (APP_URL es el frontend).
          url: (rails_blob_url(c.image, host: request.base_url) rescue nil),
          title: c.name,
          category: c.category.name,
          tags: c.tag_list
        }
      },
      pagination: {
        current: cases.current_page,
        total: cases.total_pages
      }
    }
  end
end
