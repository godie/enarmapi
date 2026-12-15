class ApplicationMailer < ActionMailer::Base
  default from: ENV.fetch("MAILER_FROM", "no-reply@enarm.godieboy.com")
  layout "mailer"
end
