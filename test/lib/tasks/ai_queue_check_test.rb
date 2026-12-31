require "test_helper"
require "rake"

class AiQueueCheckTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    Rake.application = Rake::Application.new
    Rake.application.rake_require("tasks/ai_queue_check", [ Rails.root.join("lib").to_s ])
    Rake::Task.define_task(:environment)
    @task = Rake::Task["ai_queue:verify"]
    @previous_adapter = ActiveJob::Base.queue_adapter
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
    SolidQueue::Job.delete_all
    SolidQueue::Process.delete_all
  end

  def verify_and_consume
    @task.reenable
    consumer = Thread.new { @task.invoke }
    # El consumidor real del adapter Solid Queue procesa el canario encolado.
    worker = SolidQueue::Worker.new(queues: [ "default" ], polling_interval: 0.05, threads: 1)
    begin
      worker.start
      consumer.join(2)
    ensure
      worker.stop
      consumer.join(2)
      # SolidQueue::Worker#stop no cierra su self-pipe: hacerlo aqui evita
      # descriptores y hilos colgados al finalizar la suite.
      worker.instance_variable_get(:@self_pipe)&.each_value { |io| io.close unless io.closed? }
      assert_not consumer.alive?, "El verificador no termino a tiempo"
    end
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
    # El canario falla intencionalmente y su hilo muere reportando por stderr;
    # capturamos y silenciamos ese ruido sin cambiar el comportamiento de produccion.
    capture = StringIO.new
    prev_stderr = $stderr
    $stderr = capture
    begin
      error = assert_raises(RuntimeError) { verify_and_consume }
    ensure
      $stderr = prev_stderr
    end
    assert_includes capture.string, "El trabajo canario fallo"
    assert_includes error.message, "fallo durante su ejecucion"
  end
end
