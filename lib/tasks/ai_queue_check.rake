namespace :ai_queue do
  desc "Verifica migraciones, adaptador y consumo de Solid Queue mediante un trabajo canario"
  task verify: :environment do
    required = %w[solid_queue_jobs solid_queue_ready_executions solid_queue_processes]
    missing = required.reject { |table| ActiveRecord::Base.connection.table_exists?(table) }
    if missing.any?
      raise "Faltan tablas de Solid Queue (#{missing.join(', ')}): ejecuta bin/rails db:migrate antes de habilitar el consumo"
    end

    unless ActiveJob::Base.queue_adapter.is_a?(ActiveJob::QueueAdapters::SolidQueueAdapter)
      raise "Adaptador de cola #{ActiveJob::Base.queue_adapter.class}, se esperaba SolidQueue"
    end

    job = QueueCanaryJob.perform_later
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
    while SolidQueue::Job.exists?(active_job_id: job.job_id)
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        raise "Sin consumidor activo: define SOLID_QUEUE_IN_PUMA=1 o ejecuta bin/jobs"
      end
      sleep 0.5
    end

    puts "Solid Queue verificado: trabajo canario #{job.job_id} consumido"
  end
end
