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

  # Mirrors production `Server.serve`: the control daemon is booted via
  # `serve_thread` while WEBrick runs on the main thread. `with_sse` installs
  # the real ShutdownTraps chain and holds one active /metrics/stream subscriber
  # (plus the stdlib Timeout watcher thread created by Net::HTTP in production).
  SERVE_CHILD_SCRIPT = <<~'RUBY'
    $stdout.sync = true
    require 'timeout'
    require 'citri/dashboard'

    dir, port, with_sse = ARGV[0], Integer(ARGV[1]), ARGV[2] == 'sse'
    conf = <<~CONF
      CITRI_USER=test
      CITRI_DIR=#{dir}
      CITRI_ALLOWED_HOST=127.0.0.1
      CITRI_PUBLISHER_URL=http://127.0.0.1:9
      CITRI_SERVER_SOCKET=#{dir}/control.sock
      CITRI_SERVER_TOKEN_FILE=#{dir}/token
      CITRI_SERVER_AUDIT_LOG=#{dir}/audit.jsonl
      CITRI_AUTOUP_BACKENDS=
      CITRI_API_KEY=
      CITRI_BUSY_STRICT=
      CITRI_AUTO_SWITCH=
      CITRI_PORT=#{port}
      CITRI_CONFIG_DIR=#{dir}
    CONF
    File.write(File.join(dir, 'server.conf'), conf)

    # A callable pre-existing trap (rackup's server.shutdown) plus the stdlib
    # Timeout watcher thread (created by Net::HTTP read timeouts in prod): if
    # nothing escalates INT/TERM to DEFAULT, the process hangs on shutdown.
    %w[INT TERM].each { |sig| Signal.trap(sig) { nil } }

    app = ->(_env) { [200, { 'content-type' => 'text/plain' }, ['ok']] }
    if with_sse
      hooks = Object.new
      hooks.instance_variable_set(:@trap_mutex, Mutex.new)
      hooks.extend(Citri::Dashboard::ShutdownTraps)
      hooks.define_singleton_method(:shutdown_resource!) { nil }
      body = Kernel.proc do |stream|
        stream.write("event: snapshot\ndata: {}\n\n")
        stream.flush if stream.respond_to?(:flush)
        loop { sleep 0.2 }
      rescue Errno::EPIPE, Errno::ECONNRESET, IOError
        nil
      ensure
        stream.close rescue nil
      end
      sse = lambda do |env|
        hooks.install_shutdown_traps
        [200, { 'content-type' => 'text/event-stream' }, body]
      end
      app = ->(env) { env['PATH_INFO'] == '/metrics/stream' ? sse.call(env) : [200, { 'content-type' => 'text/plain' }, ['ok']] }
    end
    Timeout.timeout(0.01) { nil }

    exit Citri::Dashboard::Server.serve(
      ['--conf', File.join(dir, 'server.conf'), '--port', port.to_s],
      stdout: $stdout, stderr: $stderr,
      supervisor_factory: ->(_conf) { Object.new },
      server: app
    )
  RUBY

  def setup
    @saved_int = Signal.trap('INT', 'DEFAULT')
    @saved_term = Signal.trap('TERM', 'DEFAULT')
    @child = nil
    @dir = Dir.mktmpdir('citri-shutdown')
    File.write(File.join(@dir, 'server.rb'), CHILD_SCRIPT)
    File.write(File.join(@dir, 'serve.rb'), SERVE_CHILD_SCRIPT)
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

  def test_serve_sigterm_exits_without_sse_subscriber
    assert_serve_exits_on('TERM', sse: false)
  end

  def test_serve_sigterm_exits_with_active_sse_subscriber
    assert_serve_exits_on('TERM', sse: true)
  end

  private

  # Spawns `Server.serve` with production wiring (serve_thread + WEBrick),
  # optionally opens one /metrics/stream SSE client, sends `sig`, and asserts
  # exit within 5s (a hung process prevents systemd Restart=always).
  def assert_serve_exits_on(sig, sse:)
    port = free_port
    out_path = File.join(@dir, 'serve.out')
    lib = File.expand_path('../lib', __dir__)
    @child = Process.spawn(RbConfig.ruby, "-I#{lib}", File.join(@dir, 'serve.rb'),
                           @dir, port.to_s, sse ? 'sse' : 'plain',
                           out: out_path, err: out_path)
    client = nil
    begin
      deadline = Time.now + 10
      until File.exist?(out_path) && File.read(out_path).include?('listening on')
        raise "serve child never became ready\n#{File.read(out_path)}" if Time.now > deadline

        sleep 0.05
      end
      if sse
        begin
          client = open_sse_and_wait(port)
        rescue StandardError => e
          raise "#{e.class}: #{e.message}\n--- child output ---\n#{File.read(out_path)}"
        end
      end

      Process.kill(sig, @child)
      Timeout.timeout(5) { Process.wait2(@child) }
      @child = nil
    rescue Timeout::Error
      raise "serve did not exit within 5s of SIG#{sig} (sse=#{sse}; systemd would not restart)\n#{File.read(out_path)}"
    ensure
      client&.close rescue nil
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
