# Trabajo sin efectos de negocio para verificar que Solid Queue consume en produccion.
class QueueCanaryJob < ActiveJob::Base
  queue_as :default
  self.log_arguments = false

  def perform
    Rails.logger.info("QueueCanaryJob: trabajo canario consumido")
  end
end
