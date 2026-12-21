# Redirige al frontend usando el origen validado en APP_URL. Los correos nuevos
# enlazan directo al frontend, pero esta ruta se conserva como fallback seguro.
class RedirectsController < ApplicationController
  def reset_password
    origin = FrontendUrl.origin!
    token = CGI.escape(params[:token].to_s)
    redirect_to "#{origin}/reset-password#token=#{token}", allow_other_host: true
  end
end
