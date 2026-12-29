require "test_helper"
require "rake"

class AiQueueCheckTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_rake_application = Rake.application
    Rake.application = Rake::Application.new
    Rake.application.rake_require("tasks/ai_queue_check", [ Rails.root.join("lib").to_s ])
    Rake::Task.define_task(:environment)
    @task = Rake::Task["ai_queue:verify"]
    @previous_adapter = ActiveJob::Base.queue_adapter
    @previous_preserve_finished_jobs = SolidQueue.preserve_finished_jobs
    ActiveJob::Base.queue_adapter = :solid_queue
    SolidQueue.preserve_finished_jobs = true
  end

  teardown do
    QueueCanaryJob.class_eval do
      if method_defined?(:original_perform)
        alias_method :perform, :original_perform
        remove_method :original_perform
      end
    end
    ActiveJob::Base.queue_adapter = @previous_adapter
    SolidQueue.preserve_finished_jobs = @previous_preserve_finished_jobs
    Rake.application = @previous_rake_application
    SolidQueue::Job.delete_all
  end

  def verify_and_consume
    @task.reenable
    consumer = Thread.new { @task.invoke }
    consumer.report_on_exception = false
    # El consumidor real del adapter Solid Queue procesa el canario encolado.
    worker = SolidQueue::Worker.new(queues: [ "default" ], polling_interval: 0.05, threads: 1)
    worker.start
    timed_out = false
    begin
      timed_out = consumer.join(5).nil?
    ensure
      worker.stop
      if consumer.alive?
        consumer.kill
        consumer.join(1)
      end
    end
    raise "El verificador no termino a tiempo" if timed_out

    consumer.value
  end

  test "verifier succeeds with finished-row retention on and detects failed execution" do
    assert_output(/trabajo canario .* completado/) { assert_equal false, verify_and_consume.is_a?(Exception) }
    canary = SolidQueue::Job.find_by!(class_name: "QueueCanaryJob")
    assert_not_nil canary.finished_at
    assert_not SolidQueue::FailedExecution.exists?(job_id: canary.id)

    canary.destroy!
    # El worker corre en otro hilo: Mocha no propaga el stub entre hilos.
    QueueCanaryJob.class_eval do
      alias_method :original_perform, :perform
      def perform
        raise "fallo sintetico"
      end
    end
    error = assert_raises(RuntimeError) { result = verify_and_consume; raise result if result.is_a?(Exception) }
    assert_includes error.message, "fallo durante su ejecucion"
  end
end
