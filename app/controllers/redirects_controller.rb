# Redirige al frontend. El link del correo apunta a la API (que es donde se
# genera), pero el usuario debe caer en la app web.
class RedirectsController < ApplicationController
  def reset_password
    app_url = ENV.fetch("APP_URL", "https://enarm.godieboy.com").chomp("/")
    token = params[:token]
    redirect_to "#{app_url}/reset-password?token=#{CGI.escape(token.to_s)}", allow_other_host: true
  end
end
