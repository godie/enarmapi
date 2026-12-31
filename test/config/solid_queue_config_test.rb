require "test_helper"

class SolidQueueConfigTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "configured queues prioritize default over ai and the worker claims jobs from both" do
    config = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/queue.yml")).deep_symbolize_keys.fetch(:test)
    queues = config.fetch(:workers).first.fetch(:queues)
    assert_equal [ "default", "ai" ], queues

    worker_options = config.fetch(:workers).first.except(:processes)
    worker = SolidQueue::Worker.new(**worker_options)
    assert_equal [ "default", "ai" ], worker.queues
    assert_operator ActiveRecord::Base.connection_pool.size, :>=, worker_options.fetch(:threads).to_i + 2

    previous_adapter = ActiveJob::Base.queue_adapter
    begin
      ActiveJob::Base.queue_adapter = :solid_queue
      ai_jobs = Array.new(6) { QueueCanaryJob.set(queue: :ai).perform_later }
      default_job = QueueCanaryJob.set(queue: :default).perform_later

      claimed = {}
      begin
        worker = SolidQueue::Worker.new(**worker_options)
        worker.start
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
        sleep 0.2
        expected = [ default_job ] + ai_jobs.first(worker_options.fetch(:threads))
        while claimed.size < expected.size && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
          SolidQueue::Job.where(active_job_id: expected.map(&:job_id))
                        .where.not(finished_at: nil)
                        .pluck(:active_job_id, :queue_name).each { |id, queue| claimed[id] = queue }
          sleep 0.05
        end
      ensure
        worker.stop
        worker.instance_variable_get(:@thread)&.join(2)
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

  test "puma boots with SOLID_QUEUE_IN_PUMA and loads the Solid Queue plugin" do
    db = ActiveRecord::Base.connection_db_config.configuration_hash
    port = 20_000 + SecureRandom.random_number(10_000)
    env = {
      "SOLID_QUEUE_IN_PUMA" => "1",
      "RAILS_ENV" => "test",
      "SECRET_KEY_BASE" => "synthetic-test-secret-key-base",
      "DATABASE_URL" => "mysql2://#{URI.encode_www_form_component(db[:username].to_s)}:#{URI.encode_www_form_component(db[:password].to_s)}@#{db[:host]}:#{db[:port]}/#{db[:database]}",
      "DATABASE_HOST" => db[:host],
      "DATABASE_PORT" => db[:port].to_s,
      "DATABASE_USER" => db[:username],
      "DATABASE_PASSWORD" => db[:password].to_s
    }

    previous_adapter = ActiveJob::Base.queue_adapter
    begin
      ActiveJob::Base.queue_adapter = :solid_queue

      log = Tempfile.new("puma-solid-queue")
      pid = Process.spawn(env, "bundle", "exec", "puma", "-C", Rails.root.join("config/puma.rb").to_s,
                         "-t", "5:5", "-w", "2", "-p", port.to_s,
                         chdir: Rails.root.to_s, out: log.path, err: log.path)
      begin
        booted = false
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 15
        while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline && !booted
          if Process.waitpid(pid, Process::WNOHANG)
            flunk "Puma termino antes de arrancar: #{File.read(log.path)}"
          end
          sleep 0.2
          booted = File.read(log.path).include?("Listening on")
        end
        assert booted, "Puma no arranco: #{File.read(log.path)}"

        # Give the after_booted event time to fire and start Solid Queue supervisor
        sleep 3

        # Verify the Solid Queue supervisor started by checking for registered processes
        assert_operator SolidQueue::Process.uncached { SolidQueue::Process.count }, :>, 0,
          "El supervisor async no registro procesos tras arrancar Puma: #{File.read(log.path)}"

        # Enqueue canary after Puma is up and verify the supervisor consumes it
        canary = QueueCanaryJob.set(queue: :default).perform_later

        finished = false
        finish_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
        while Process.clock_gettime(Process::CLOCK_MONOTONIC) < finish_deadline && !finished
          if Process.waitpid(pid, Process::WNOHANG)
            flunk "Puma termino antes de consumir el canario: #{File.read(log.path)}"
          end
          # The test executor enables the query cache: without uncached the
          # first read would be replayed until the deadline.
          sj = SolidQueue::Job.uncached { SolidQueue::Job.find_by(active_job_id: canary.job_id) }
          if sj&.finished? && !SolidQueue::FailedExecution.uncached { SolidQueue::FailedExecution.exists?(job_id: sj.id) }
            finished = true
            break
          end
          sleep 0.5
        end
        assert finished, "El supervisor async no consumo el canario tras arrancar Puma: #{File.read(log.path)}"
        assert_includes File.read(log.path), "Workers: 2"
      ensure
        Process.kill("TERM", pid) rescue nil
        Process.waitpid(pid) rescue nil
        log.close!
      end
    ensure
      ActiveJob::Base.queue_adapter = previous_adapter
      SolidQueue::Job.delete_all
      SolidQueue::Process.delete_all
    end
  end
end
