require "test_helper"
require "open3"
require "socket"
require "tempfile"

class SolidQueueConfigTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "configured queues prioritize default over ai and the worker claims jobs from both" do
    config = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/queue.yml")).deep_symbolize_keys.fetch(:test)
    queues = config.fetch(:workers).first.fetch(:queues)
    assert_equal [ "default", "ai" ], queues

    # Configuracion real del worker, con los valores ya evaluados por ERB.
    worker_options = config.fetch(:workers).first.except(:processes)
    worker = SolidQueue::Worker.new(**worker_options)
    assert_equal [ "default", "ai" ], worker.queues
    # Presupuesto de conexiones: 3 hilos de ejecucion + polling + heartbeat.
    assert_operator ActiveRecord::Base.connection_pool.size, :>=, worker_options.fetch(:threads) + 2

    previous_adapter = ActiveJob::Base.queue_adapter
    begin
      ActiveJob::Base.queue_adapter = :solid_queue
      # Con backlog de IA, el orden [default, ai] asegura que el mantenimiento
      # de la cola default avance antes de agotar los slots con trabajos de IA.
      ai_jobs = Array.new(6) { QueueCanaryJob.set(queue: :ai).perform_later }
      default_job = QueueCanaryJob.set(queue: :default).perform_later

      claimed = {}
      begin
        worker.start
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        sleep 0.2
        expected = [ default_job ] + ai_jobs.first(worker_options.fetch(:threads))
        while claimed.size < expected.size && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
          ids = expected.map(&:job_id)
          SolidQueue::Job.where(active_job_id: ids).where.not(finished_at: nil)
                        .pluck(:active_job_id, :queue_name).each { |id, queue| claimed[id] = queue }
          sleep 0.05
        end
      ensure
        worker.stop
        consumer = worker.instance_variable_get(:@thread)
        consumer&.join(2)
        worker.instance_variable_get(:@self_pipe)&.each_value { |io| io.close unless io.closed? }
      end

      assert_equal "default", claimed[default_job.job_id]
      assert_equal 1, claimed.count { |_id, queue| queue == "default" }
      assert_operator claimed.count { |_id, queue| queue == "ai" }, :>=, 1
    ensure
      ActiveJob::Base.queue_adapter = previous_adapter
      SolidQueue::Job.delete_all
      SolidQueue::Process.delete_all
    end
  end

  test "puma boots cleanly with SOLID_QUEUE_IN_PUMA and Render worker arguments" do
    # Proceso limpio con el comando de Render (-t 5:5, -w 2) y el flag activado.
    # Se detiene en cuanto escucha: valida config/puma.rb y el plugin sin dejar servidor.
    port = 19_997
    env = {
      "SOLID_QUEUE_IN_PUMA" => "1",
      "RAILS_ENV" => "production",
      "SECRET_KEY_BASE" => "synthetic-test-secret-key-base",
      "DATABASE_URL" => "mysql2://root@127.0.0.1:3306/enarmapi_test"
    }
    log = Tempfile.new("puma-solid-queue")
    pid = Process.spawn(env, "bundle", "exec", "puma", "-C", Rails.root.join("config/puma.rb").to_s,
                         "-t", "5:5", "-w", "2", "-p", port.to_s,
                         chdir: Rails.root.to_s, out: log.path, err: log.path)
    begin
      ready = false
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 15
      until Process.waitpid(pid, Process::WNOHANG) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        begin
          TCPSocket.new("127.0.0.1", port).close
          ready = true
          break
        rescue Errno::ECONNREFUSED
          sleep 0.2
        end
      end
      assert ready, "Puma no arranco con SOLID_QUEUE_IN_PUMA=1: #{File.read(log.path)}"
      assert_includes File.read(log.path), "Workers: 2"
    ensure
      Process.kill("TERM", pid) rescue nil
      Process.waitpid(pid) rescue nil
      log.close!
    end
  end
end
