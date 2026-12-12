# frozen_string_literal: true

require "test_helper"
require "pty"
require "timeout"
require "tmpdir"

class TestTui < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def test_dashboard_renders_every_panel_and_quits_on_q
    output = +"".b
    exit_status = nil

    Dir.mktmpdir do |dir|
      previous = ENV["SIGX_DATA_DIR"]
      ENV["SIGX_DATA_DIR"] = dir
      begin
        PTY.spawn(*command, chdir: ROOT) do |reader, writer, pid|
          begin
            wait_for(reader, output, /sigx \d+\.\d+\.\d+/, 30)
            writer.write("1")
            wait_for(reader, output, /^定位/, 15)
            writer.write("2")
            wait_for(reader, output, /SDR 频谱/, 15)
            writer.write("3")
            wait_for(reader, output, /战术 PPI/, 15)
            writer.write("7")
            wait_for(reader, output, /邪恶双胞胎/, 15)
            writer.write("q")
            exit_status = drain(reader, output, pid, 15)
          rescue Timeout::Error
            flunk "TUI did not respond in time, head: #{text_of(output)[0, 600]}"
          rescue EOFError, Errno::EIO
            flunk "TUI exited early, head: #{text_of(output)[0, 600]} / tail: #{text_of(output)[-800..]}"
          ensure
            writer.close unless writer.closed?
            stop(pid)
          end

          assert_predicate exit_status, :success?,
                           "TUI exited with status #{exit_status&.exitstatus}"
        end
      ensure
        ENV["SIGX_DATA_DIR"] = previous
      end
    end

    text = text_of(output)
    assert_includes text, "1 总览"
    assert_includes text, "2 频谱"
    assert_includes text, "3 雷达"
    assert_includes text, "7 告警"
    assert_includes text, "秒后扫描"
  end

  def test_tui_refuses_to_start_without_a_tty
    Dir.mktmpdir do |dir|
      db = Sigx::Db.new(File.join(dir, "sigx.db"))
      tui = Sigx::Tui.new(runner: Sigx::Runner.new(db: db), db: db, interval: 1)

      fake_tty(stdin: false, stdout: false) do
        error = assert_raises(Sigx::Error) { tui.run }
        assert_match(/interactive terminal/, error.message)
      end
      db.close
    end
  end

  private

  def command
    ["bundle", "exec", "bin/sigx", "tui",
     "--fixture", "spec/fixtures/scan_bundle.json", "--location", "--lan", "--interval", "1"]
  end

  # 从 pty 读取，直到 +buffer+ 命中 +pattern+ 或超时。
  # 缓冲区保持二进制：一次读取可能截断多字节字符，因此用
  # scrub 后的 UTF-8 视图去做匹配。
  def wait_for(reader, buffer, pattern, timeout)
    deadline = Time.now + timeout
    until text_of(buffer).match?(pattern)
      raise Timeout::Error if Time.now > deadline

      next unless IO.select([reader], nil, nil, 0.2)

      buffer << reader.readpartial(4096)
    end
  end

  def text_of(buffer)
    buffer.dup.force_encoding(Encoding::UTF_8).scrub
  end

  # 子进程退出期间持续读取 pty：如果没人读，TUI 会阻塞在自己的输出上，
  # 永远走不到退出流程。
  def drain(reader, buffer, pid, timeout)
    deadline = Time.now + timeout
    loop do
      return $? if Process.waitpid(pid, Process::WNOHANG)
      raise Timeout::Error if Time.now > deadline
      next unless IO.select([reader], nil, nil, 0.1)

      begin
        buffer << reader.readpartial(4096)
      rescue EOFError, Errno::EIO
        nil
      end
    end
  end

  def stop(pid)
    Process.kill("KILL", pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    reap(pid)
  end

  def reap(pid)
    deadline = Time.now + 5
    loop do
      return if Process.waitpid(pid, Process::WNOHANG)
      raise "child #{pid} survived SIGKILL" if Time.now > deadline

      sleep 0.05
    end
  rescue Errno::ECHILD
    nil
  end

  def fake_tty(stdin:, stdout:)
    $stdin.define_singleton_method(:tty?) { stdin }
    $stdout.define_singleton_method(:tty?) { stdout }
    yield
  ensure
    $stdin.singleton_class.send(:remove_method, :tty?)
    $stdout.singleton_class.send(:remove_method, :tty?)
  end
end
