require "test_helper"

class SolidQueueConfigTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "configured queues are a YAML list and the worker claims jobs from both ai and default" do
    config = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/queue.yml")).deep_symbolize_keys.fetch(:test)
    queues = config.fetch(:workers).first.fetch(:queues)
    assert_equal [ "ai", "default" ], queues

    # Configuracion real del worker, con los valores ya evaluados por ERB.
    worker_options = config.fetch(:workers).first.except(:processes)
    worker = SolidQueue::Worker.new(**worker_options)
    assert_equal [ "ai", "default" ], worker.queues
    # Presupuesto de conexiones: 3 hilos de ejecucion + polling + heartbeat.
    assert_operator ActiveRecord::Base.connection_pool.size, :>=, worker_options.fetch(:threads) + 2

    previous_adapter = ActiveJob::Base.queue_adapter
    begin
      ActiveJob::Base.queue_adapter = :solid_queue
      ai_job = QueueCanaryJob.perform_later
      ai_job.queue_name = "ai"
      ai_job.enqueue
      default_job = QueueCanaryJob.perform_later
      default_job.queue_name = "default"
      default_job.enqueue

      claimed = []
      begin
        worker.start
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        sleep 0.2
        while claimed.size < 2 && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
          claimed.concat(SolidQueue::Job.where(active_job_id: [ ai_job.job_id, default_job.job_id ])
                          .where.not(finished_at: nil).pluck(:active_job_id))
          claimed.uniq!
          sleep 0.05
        end
      ensure
        worker.stop
        consumer = worker.instance_variable_get(:@thread)
        consumer&.join(2)
        worker.instance_variable_get(:@self_pipe)&.each_value { |io| io.close unless io.closed? }
      end

      assert_equal [ ai_job.job_id, default_job.job_id ].sort, claimed.sort
    ensure
      ActiveJob::Base.queue_adapter = previous_adapter
      SolidQueue::Job.delete_all
      SolidQueue::Process.delete_all
    end
  end
end
