# frozen_string_literal: true

require "open3"

module Sigx
  # 以硬超时运行外部命令，避免卡死的 termux-api 调用拖住整个 CLI。
  module Command
    Result = Struct.new(:stdout, :stderr, :status, :timed_out, :missing, keyword_init: true) do
      def success?
        !timed_out && !missing && !status.nil? && status.success?
      end

      def failure?
        !success?
      end
    end

    module_function

    def run(*argv, timeout: 15)
      stdout = +""
      stderr = +""
      timed_out = false

      Open3.popen3(*argv) do |stdin, out, err, wait_thr|
        stdin.close
        readers = [out, err]
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout

        until readers.empty?
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          if remaining <= 0
            timed_out = true
            terminate(wait_thr.pid)
            break
          end

          ready = IO.select(readers, nil, nil, remaining)
          break if ready.nil?

          ready[0].each do |io|
            chunk = io.read_nonblock(4096, exception: false)
            case chunk
            when :wait_readable
              next
            when nil
              readers.delete(io)
            else
              io.equal?(out) ? stdout << chunk : stderr << chunk
            end
          end
        end

        next if timed_out

        return Result.new(stdout: stdout, stderr: stderr, status: wait_thr.value,
                         timed_out: false, missing: false)
      end

      Result.new(stdout: stdout, stderr: stderr, status: nil, timed_out: true, missing: false)
    rescue Errno::ENOENT
      Result.new(stdout: "", stderr: "找不到命令：#{argv.first}", status: nil,
                 timed_out: false, missing: true)
    end

    def terminate(pid)
      Process.kill("TERM", pid)
      sleep 0.2
      Process.kill("KILL", pid)
    rescue Errno::ESRCH
      nil
    end
  end
end
