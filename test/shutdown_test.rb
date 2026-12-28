# frozen_string_literal: true

require_relative 'test_helper'
require 'net/http'
require 'socket'
require 'tmpdir'
require 'rbconfig'
require 'timeout'

# Real-signal shutdown tests: a WEBrick child (rackup's INT behavior, no TERM
# trap) with one active /metrics/stream client must exit within 5s of SIGINT
# or SIGTERM, and no trap-context error may appear on stderr.
class ShutdownTest < Minitest::Test
  CHILD_SCRIPT = <<~'RUBY'
    require 'webrick'
    require 'rackup'
    require 'citri/dashboard'

    class Engine
      def observe; self; end
    end

    port = Integer(ARGV[0])
    app = Rack::Builder.new do
      use Citri::Dashboard::Middleware, Engine.new
      run ->(_env) { [200, { 'content-type' => 'text/plain' }, ['ok']] }
    end
    server = WEBrick::HTTPServer.new(Port: port, BindAddress: '127.0.0.1',
                                     Logger: WEBrick::Log.new(File::NULL),
                                     AccessLog: [])
    server.mount('/', Rackup::Handler::WEBrick, app)
    trap('INT') { server.shutdown }
    puts 'READY'
    $stdout.flush
    server.start
  RUBY

  # Mirrors production `serve`: the control Daemon installs process-wide
  # INT/TERM traps from a background thread while the main thread runs WEBrick.
  # TERM must end the process so systemd Restart=always fires.
  DAEMON_CHILD_SCRIPT = <<~'RUBY'
    require 'citri/dashboard'

    dir = ARGV[0]
    socket_path = File.join(dir, 'control.sock')
    daemon = Citri::Dashboard::Server::Daemon.new(
      socket_path: socket_path,
      token_path: File.join(dir, 'token'),
      audit_path: File.join(dir, 'audit.jsonl'),
      logger: File::NULL
    )
    Thread.new { daemon.run }
    sleep 0.01 until File.socket?(socket_path)
    puts 'READY'
    $stdout.flush
    sleep 60
  RUBY

  def setup
    @saved_int = Signal.trap('INT', 'DEFAULT')
    @saved_term = Signal.trap('TERM', 'DEFAULT')
    @child = nil
    @dir = Dir.mktmpdir('citri-shutdown')
    File.write(File.join(@dir, 'server.rb'), CHILD_SCRIPT)
    File.write(File.join(@dir, 'daemon.rb'), DAEMON_CHILD_SCRIPT)
    token_path = File.join(@dir, 'token')
    File.write(token_path, 'test-token')
    File.chmod(0o600, token_path)
  end

  def teardown
    if @child
      begin
        Process.kill('KILL', @child)
      rescue Errno::ESRCH
      end
      begin
        Process.wait(@child)
      rescue Errno::ECHILD
      end
    end
    FileUtils.remove_entry(@dir) if @dir && Dir.exist?(@dir)
    Signal.trap('INT', @saved_int)
    Signal.trap('TERM', @saved_term)
  end

  # Boots the child, opens one SSE client, reads the first snapshot frame,
  # sends `sig`, and waits up to 5s for a clean exit. Returns [status, stderr].
  def signal_child_and_wait(sig)
    port = free_port
    err_path = File.join(@dir, 'stderr.log')
    lib = File.expand_path('../lib', __dir__)
    @child = Process.spawn(RbConfig.ruby, "-I#{lib}", File.join(@dir, 'server.rb'), port.to_s,
                           out: err_path, err: err_path)

    begin
      body = open_sse_and_wait(port)
    rescue StandardError => e
      raise "#{e.class}: #{e.message}\n--- child output ---\n#{File.read(err_path)}"
    end
    Process.kill(sig, @child)

    status = nil
    begin
      Timeout.timeout(5) { status = Process.wait2(@child)[1] }
    rescue Timeout::Error
      begin
        Process.kill('KILL', @child)
      rescue Errno::ESRCH
      end
      begin
        Process.wait(@child)
      rescue Errno::ECHILD
      end
      raise "server did not exit within 5s of SIG#{sig}\n--- child output ---\n#{File.read(err_path)}"
    end
    @child = nil
    body.close rescue nil
    [status, File.read(err_path)]
  end

  def test_sigint_exits_cleanly_with_active_sse_subscriber
    status, stderr = signal_child_and_wait('INT')
    assert status&.success?, "child did not exit successfully on SIGINT (status #{status.inspect})"
    refute_match(/trap context/, stderr, "trap-context error on stderr: #{stderr}")
  end

  def test_sigterm_exits_cleanly_with_active_sse_subscriber
    status, stderr = signal_child_and_wait('TERM')
    assert status&.success?, "child did not exit successfully on SIGTERM (status #{status.inspect})"
    refute_match(/trap context/, stderr, "trap-context error on stderr: #{stderr}")
  end

  def test_daemon_sigterm_exits_process_for_systemd_restart
    assert_daemon_exits_on('TERM')
  end

  def test_daemon_sigint_exits_process
    assert_daemon_exits_on('INT')
  end

  private

  # Spawns the Daemon child, waits for READY, sends `sig`, and asserts exit
  # within 5s (a hung process prevents systemd Restart=always after an update).
  def assert_daemon_exits_on(sig)
    out_path = File.join(@dir, 'daemon.out')
    lib = File.expand_path('../lib', __dir__)
    @child = Process.spawn(RbConfig.ruby, "-I#{lib}", File.join(@dir, 'daemon.rb'), @dir,
                           out: out_path, err: out_path)
    deadline = Time.now + 10
    until File.exist?(out_path) && File.read(out_path).include?('READY')
      raise "daemon child never became ready\n#{File.read(out_path)}" if Time.now > deadline

      sleep 0.05
    end

    Process.kill(sig, @child)
    begin
      Timeout.timeout(5) { Process.wait2(@child) }
      @child = nil
    rescue Timeout::Error
      raise "daemon did not exit within 5s of SIG#{sig} (systemd would not restart)\n#{File.read(out_path)}"
    end
  end

  def free_port
    server = TCPServer.open('127.0.0.1', 0)
    port = server.addr[1]
    server.close
    port
  end

  def open_sse_and_wait(port)
    deadline = Time.now + 10
    begin
      tcp = TCPSocket.new('127.0.0.1', port)
    rescue Errno::ECONNREFUSED
      raise 'server never became ready' if Time.now > deadline

      sleep 0.1
      retry
    end
    tcp.write("GET /metrics/stream HTTP/1.1\r\nHost: 127.0.0.1:#{port}\r\nAccept: text/event-stream\r\n\r\n")
    buffer = +''
    loop do
      buffer << tcp.readpartial(4096)
      break if buffer.include?("\n\n") && buffer.include?('event: snapshot')

      raise 'no snapshot frame before timeout' if Time.now > deadline
    end
    tcp
  end
end
