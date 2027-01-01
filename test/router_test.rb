# frozen_string_literal: true

require 'test_helper'
require 'citri/router'
require_relative 'sse_test' # FakeStream

# W2-T2: Router dispatch + Forwarder relay. No real sockets: `http_factory`
# injected (proxy_test pattern), fake supervisor/forwarder/dashboard.
class RouterTest < Minitest::Test
  CATALOG = {
    'muse' => { ru: 'examples/config_muse.ru', models: ['muse'] },
    'qwen4' => { ru: 'examples/config_qwen4.ru', models: ['qwen3-32b'] }
  }.freeze

  # Supervisor stand-in: backend => entry, mounted = first ready. `counted`
  # records backends routed through count_request (HF15).
  class FakeSupervisor
    attr_reader :counted, :begun, :ended, :live_notes

    def initialize(engines = {})
      @engines = engines
      @counted = []
      @begun = []
      @ended = []
      @live_notes = []
    end

    def status(backend)
      entry = @engines[backend]
      entry&.dup
    end

    def begin_request(backend)
      @begun << backend
    end

    def end_request(backend, cut: false)
      @ended << [backend, cut]
    end

    def note_live(backend, id: nil, prompt_tokens: nil)
      @live_notes << [backend, id, prompt_tokens]
    end

    def mounted
      @engines.find { |_name, entry| entry[:state] == 'ready' }
    end

    def statuses
      @engines.transform_values(&:dup)
    end

    def count_request(backend)
      @counted << backend
    end
  end

  # Supervisor stand-in for auto_switch (HF14 behavioral): switch() records
  # the backend and really mounts it (others stopped) so the router's
  # post-switch status read sees a ready engine with its port.
  class SwitchRecordingSupervisor
    attr_reader :switches

    def initialize(engines, ports)
      @engines = engines
      @ports = ports # backend => port it gets when switched to
      @switches = []
    end

    def status(backend)
      entry = @engines[backend]
      entry&.dup
    end

    def mounted
      @engines.find { |_name, entry| entry[:state] == 'ready' }
    end

    def switch(backend)
      @switches << backend
      @engines.each_value do |entry|
        entry[:state] = 'stopped'
        entry[:port] = nil
      end
      entry = @engines[backend]
      entry[:state] = 'ready'
      entry[:port] = @ports.fetch(backend)
      { ok: true, code: nil }
    end
  end

  # Forwarder stand-in: records (host, port, path, method, body, stream).
  class FakeForwarder
    attr_reader :calls

    def initialize(response = [200, { 'content-type' => 'application/json' }, ['{"ok":true}']])
      @response = response
      @calls = []
    end

    def forward(port, path, method:, headers: {}, body: nil, stream: false, host: '127.0.0.1')
      @calls << { host: host, port: port, path: path, method: method, body: body, stream: stream }
      @response
    end
  end

  # Forwarder answering/completion vs /metrics by path (loop-guard attribution tests).
  class PathForwarder
    attr_reader :calls

    def initialize(&block)
      @block = block
      @calls = []
    end

    def forward(port, path, method:, headers: {}, body: nil, stream: false, host: '127.0.0.1')
      @calls << { port: port, path: path, method: method, body: body, stream: stream, host: host }
      @block.call(path, body, @calls.size)
    end
  end

  # Engine stand-in: records requests, replies with canned frames.
  class FakeUpstream
    attr_reader :requests, :finished

    def initialize(frames, code: '200', headers: {})
      @frames = frames
      @code = code
      @headers = headers
      @requests = []
      @finished = false
    end

    def request(req)
      @requests << req
      reply = FakeReply.new(@code, @headers, @frames)
      yield reply if block_given?
      reply
    end

    def finish
      @finished = true
    end

    def finished?
      @finished
    end
  end

  class FakeReply
    attr_reader :code

    def initialize(code, headers, frames)
      @code = code
      @headers = headers
      @frames = frames
    end

    def each_header
      @headers.each { |name, value| yield name, value }
    end

    def body
      @frames.join
    end

    def read_body
      @frames.each { |frame| yield frame }
    end
  end

  def build_server(**opts)
    supervisor = opts.delete(:supervisor) || FakeSupervisor.new
    forwarder = opts.delete(:forwarder) || FakeForwarder.new
    dashboard = opts.delete(:dashboard) || ->(_env) { [200, { 'content-type' => 'text/html' }, ['<html>monitor</html>']] }
    Citri::Router::Server.new(catalog: opts.delete(:catalog) || CATALOG,
                              supervisor: supervisor, dashboard: dashboard,
                              forwarder: forwarder, **opts)
  end

  def env_for(path, method: 'GET', host: '127.0.0.1:8082', body: '')
    {
      'REQUEST_METHOD' => method,
      'PATH_INFO' => path,
      'QUERY_STRING' => '',
      'HTTP_HOST' => host,
      'CONTENT_TYPE' => 'application/json',
      'rack.input' => StringIO.new(body),
      'rack.errors' => StringIO.new
    }
  end

  def read_body(body)
    out = +''
    body.each { |chunk| out << chunk }
    out
  end

  # --- HostGuard on every route ---

  def test_bad_host_is_400_on_every_route
    server = build_server
    %w[/monitor /monitor/_app/x.js /dashboard /metrics /metrics/stream
       /control/status /v1/models /v1/chat/completions /nope].each do |path|
      status, headers, body = server.call(env_for(path, host: 'evil.example.com'))
      assert_equal 400, status, path
      assert_equal 'text/plain', headers['content-type']
    end
  end

  # --- /monitor* delegates unmodified ---

  def test_monitor_delegates_with_unmodified_path_info
    calls = []
    dashboard = ->(env) { calls << env; [200, { 'content-type' => 'text/html' }, ['<html>m</html>']] }
    server = build_server(dashboard: dashboard)
    res = Rack::MockRequest.new(server).get('/monitor/_app/index.js', 'HTTP_HOST' => '127.0.0.1:8082')
    assert_equal 200, res.status
    assert_equal '/monitor/_app/index.js', calls.last['PATH_INFO']
    res = Rack::MockRequest.new(server).get('/monitor', 'HTTP_HOST' => '127.0.0.1:8082')
    assert_equal 200, res.status
    assert_equal '/monitor', calls.last['PATH_INFO']
  end

  # --- /dashboard -> 302 /monitor ---

  def test_dashboard_redirects_to_monitor
    server = build_server
    res = Rack::MockRequest.new(server).get('/dashboard', 'HTTP_HOST' => '127.0.0.1:8082')
    assert_equal 302, res.status
    assert_equal '/monitor', res['location']
  end

  # --- HF-LOGIN-FIX: login/logout belongs to Session, not a 501 stub ---

  # No token (dev/test wiring): Session lets every route through, so the route
  # falls to the normal dispatch. This is the RED of the bug: L56 intercepted
  # /dashboard/login|logout here and answered 501 (container e2e: GET/POST 501).
  def test_login_without_session_is_not_a_501_stub
    server = build_server
    %w[/dashboard/login /dashboard/logout].each do |path|
      status, _headers, body = server.call(env_for(path, method: 'POST'))
      refute_equal 501, status, path
      assert_equal({ 'error' => 'not found' }, JSON.parse(read_body(body)))
    end
  end

  # Token configured: Session owns the route — GET serves the login form/page
  # (200), POST with a valid token mints the cookie (302 + set-cookie). Empty
  # build_root keeps the inline fallback form (the committed build has no
  # login.html; HF13 serves it when present — covered by router_session_test).
  def test_login_with_session_serves_form_and_mints_cookie
    Dir.mktmpdir('citri-login-empty') do |root|
      server = build_server(session: Citri::Router::Session.new(token: 'tok-aaaa', clock: FakeClock.new,
                                                                build_root: root))
      status, headers, body = server.call(env_for('/dashboard/login'))
      assert_equal 200, status
      assert_equal 'text/html; charset=utf-8', headers['content-type']
      html = body.is_a?(Array) ? body.join : body.to_s
      assert_match(/<form method="post">/, html)
      refute_includes html, 'tok-aaaa'
      post_env = env_for('/dashboard/login', method: 'POST', body: 'token=tok-aaaa')
      post_env['CONTENT_TYPE'] = 'application/x-www-form-urlencoded'
      status, headers, = server.call(post_env)
      assert_equal 302, status
      assert_equal '/monitor', headers['location']
      cookies = Array(headers['set-cookie'])
      refute_empty cookies
      assert_match(/\Acitri_session=[0-9a-f]{64};/, cookies.first)
    end
  end

  # POST with a wrong token is refused by Session (401, no cookie).
  def test_login_with_session_refuses_wrong_token
    server = build_server(session: Citri::Router::Session.new(token: 'tok-aaaa', clock: FakeClock.new))
    status, headers, body = server.call(env_for('/dashboard/login', method: 'POST',
                                                body: 'token=nope'))
    assert_equal 401, status
    assert_empty Array(headers['set-cookie'])
    assert_equal({ 'error' => 'unauthorized', 'code' => 'unauthorized' }, JSON.parse(read_body(body)))
  end

  # --- session hook (W2-T3 will plug Session in) ---

  def test_session_hook_denies_unauthorized
    server = build_server(session: ->(_env) { false })
    status, _headers, body = server.call(env_for('/monitor'))
    assert_equal 401, status
    assert_equal({ 'error' => 'unauthorized', 'code' => 'unauthorized' }, JSON.parse(read_body(body)))
  end

  # --- /v1/models: catalog union, no engine ---

  def test_v1_models_lists_catalog_union_without_engine
    forwarder = FakeForwarder.new
    server = build_server(forwarder: forwarder)
    status, _headers, body = server.call(env_for('/v1/models'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    assert_equal 'list', parsed['object']
    assert_equal [{ 'id' => 'muse' }, { 'id' => 'qwen3-32b' }], parsed['data']
    assert_empty forwarder.calls, 'no engine must be contacted for /v1/models'
  end

  # --- /v1/chat/completions routing ---

  def test_known_model_forwards_to_its_engine
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    body = '{"model":"muse","messages":[]}'
    status, = server.call(env_for('/v1/chat/completions', method: 'POST', body: body))
    assert_equal 200, status
    call = forwarder.calls.fetch(0)
    assert_equal '127.0.0.1', call[:host]
    assert_equal 9123, call[:port]
    assert_equal '/v1/chat/completions', call[:path]
    assert_equal 'POST', call[:method]
    assert_equal body, call[:body]
  end

  def test_unknown_model_forwards_to_mounted_engine
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"ghost"}'))
    assert_equal 9130, forwarder.calls.fetch(0)[:port]
  end

  # --- HF15: per-backend counter + enriched /control/status payload ---

  def test_routed_completion_counts_requests_for_its_backend
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] },
      'muse' => { state: 'ready', port: 9123, models: ['muse'] }
    )
    server = build_server(supervisor: supervisor)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse","messages":[]}'))
    assert_equal ['muse'], supervisor.counted
  end

  def test_fallback_completion_counts_for_the_serving_backend
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"ghost","messages":[]}'))
    assert_equal ['qwen4'], supervisor.counted
  end

  def test_control_status_enriches_backends_with_port_requests_uptime
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true },
                   { 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'inactive', 'active' => false }] }
    end
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: Time.now.to_i - 60, requests: 5 },
      'muse' => { state: 'stopped', port: nil, started_at: nil, requests: 2 }
    )
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    qwen4 = parsed['backends'].find { |b| b['backend'] == 'qwen4' }
    muse = parsed['backends'].find { |b| b['backend'] == 'muse' }
    assert_equal 9130, qwen4['port']
    assert_equal '127.0.0.1', qwen4['ip']
    assert_equal 5, qwen4['requests']
    assert_equal 60, qwen4['uptime']
    assert_nil muse['port']
    assert_equal 2, muse['requests']
    assert_nil muse['uptime'], 'no started_at => no uptime, never fabricated'
  end

  # --- 08-02: enriched /control/status — phase/journal/log_tail + supervisor-only entries ---

  def test_control_status_enriches_phase_phase_since_phase_elapsed_and_journal
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true }] }
    end
    since = Time.now.to_i - 12
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: Time.now.to_i - 60, requests: 5,
                   phase_since: since,
                   journal: [{ ts: since, step: 'starting' }, { ts: since + 1, step: 'ready' }] }
    )
    server = build_server(supervisor: supervisor, server_handler: bridge)
    before = Time.now.to_i
    status, _headers, body = server.call(env_for('/control/status'))
    after = Time.now.to_i
    assert_equal 200, status
    qwen4 = JSON.parse(read_body(body))['backends'].find { |b| b['backend'] == 'qwen4' }
    assert_equal 'active', qwen4['state'], 'daemon state untouched'
    assert_equal true, qwen4['active'], 'daemon active untouched'
    assert_equal 'ready', qwen4['phase']
    assert_equal since, qwen4['phase_since']
    assert_operator qwen4['phase_elapsed'], :>=, before - since
    assert_operator qwen4['phase_elapsed'], :<=, after - since
    assert_equal [{ 'ts' => since, 'step' => 'starting' }, { 'ts' => since + 1, 'step' => 'ready' }],
                 qwen4['journal']
    assert_nil qwen4['log_tail']
  end

  def test_control_status_appends_supervisor_only_backends_sorted
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true }] }
    end
    since = Time.now.to_i - 3
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: Time.now.to_i - 60, requests: 5 },
      'zeta' => { state: 'failed', port: 9411, started_at: nil, requests: 1, phase_since: since,
                  journal: [{ ts: since, step: 'failed' }], log_tail: 'boom' },
      'mock' => { state: 'ready', port: 9400, started_at: Time.now.to_i - 30, requests: 7,
                  phase_since: since, journal: [{ ts: since, step: 'ready' }] }
    )
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    backends = JSON.parse(read_body(body))['backends']
    assert_equal %w[qwen4 mock zeta], backends.map { |b| b['backend'] },
                 'supervisor-only entries appended at the end, sorted by name'
    mock = backends[1]
    assert_nil mock['unit']
    assert_equal 'active', mock['state']
    assert_equal true, mock['active']
    assert_equal '127.0.0.1', mock['ip']
    assert_equal 9400, mock['port']
    assert_equal 7, mock['requests']
    assert_equal 30, mock['uptime']
    assert_equal 'ready', mock['phase']
    assert_equal since, mock['phase_since']
    assert_equal [{ 'ts' => since, 'step' => 'ready' }], mock['journal']
    assert_nil mock['log_tail']
    zeta = backends[2]
    assert_equal 'failed', zeta['state']
    assert_equal false, zeta['active']
    assert_equal 'failed', zeta['phase']
    assert_equal 'boom', zeta['log_tail']
    assert_nil zeta['uptime']
  end

  def test_control_status_log_tail_only_when_failed
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true }] }
    end
    cases = [
      [{ state: 'failed', log_tail: 'tail-1' }, 'tail-1'],
      [{ state: 'ready', log_tail: 'residual' }, nil],
      [{ state: 'failed' }, nil]
    ]
    cases.each do |info, expected|
      supervisor = FakeSupervisor.new('qwen4' => info)
      server = build_server(supervisor: supervisor, server_handler: bridge)
      _status, _headers, body = server.call(env_for('/control/status'))
      qwen4 = JSON.parse(read_body(body))['backends'].find { |b| b['backend'] == 'qwen4' }
      assert_equal expected, qwen4['log_tail'], "info=#{info.inspect}"
      assert_equal %w[phase phase_since phase_elapsed journal log_tail].sort,
                   qwen4.keys.select { |k| %w[phase phase_since phase_elapsed journal log_tail].include?(k) }.sort,
                   'all five keys present'
    end
  end

  # Phase 17 (B8-S2): the HTTP layer must preserve the daemon's error string
  # end to end (the toast names the failing gem) and pass failed/installed/
  # restart through untouched. No token in the body.
  def test_control_action_preserves_daemon_error_and_passes_update_fields
    reply = { 'ok' => false, 'code' => 'update_failed',
              'error' => 'update failed: qwen4 (metadata_failed)',
              'restart' => true,
              'installed' => [{ 'gem' => 'citri', 'version' => '0.2.6' }],
              'failed' => { 'gem' => 'qwen4', 'code' => 'metadata_failed', 'reason' => 'http_404' } }
    bridge = ->(_action, _backend, _confirm) { reply }
    server = build_server(server_handler: bridge)
    status, _headers, body = server.call(
      env_for('/control/action', method: 'POST',
              body: JSON.generate({ action: 'update', confirm: true }))
    )
    assert_equal 502, status
    parsed = JSON.parse(read_body(body))
    assert_equal 'update failed: qwen4 (metadata_failed)', parsed['error']
    assert_equal 'update_failed', parsed['code']
    assert_equal true, parsed['restart']
    assert_equal [{ 'gem' => 'citri', 'version' => '0.2.6' }], parsed['installed']
    assert_equal({ 'gem' => 'qwen4', 'code' => 'metadata_failed', 'reason' => 'http_404' }, parsed['failed'])
    refute_includes read_body(body), 'token'
  end

  # Phase 17 (B8-S2): when the daemon carries no usable error string, the
  # HTTP layer falls back to the code (busy shape unchanged).
  def test_control_action_falls_back_to_code_when_daemon_error_absent_or_not_string
    bridge = ->(_action, _backend, _confirm) { { 'ok' => false, 'code' => 'busy' } }
    server = build_server(server_handler: bridge)
    status, _headers, body = server.call(
      env_for('/control/action', method: 'POST',
              body: JSON.generate({ action: 'stop', backend: 'qwen4', confirm: true }))
    )
    assert_equal 409, status
    parsed = JSON.parse(read_body(body))
    assert_equal 'busy', parsed['error']
    assert_equal 'busy', parsed['code']

    bridge2 = ->(_action, _backend, _confirm) { { 'ok' => false, 'code' => 'stop_failed', 'error' => 42 } }
    server2 = build_server(server_handler: bridge2)
    status2, _headers2, body2 = server2.call(
      env_for('/control/action', method: 'POST',
              body: JSON.generate({ action: 'stop', backend: 'qwen4', confirm: true }))
    )
    assert_equal 502, status2
    parsed = JSON.parse(read_body(body2))
    assert_equal 'stop_failed', parsed['error']
    assert_equal 'stop_failed', parsed['code']
  end

  def test_control_status_log_tail_scrubs_split_multibyte_char_on_truncation
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true }] }
    end
    # 4096 bytes: the last 2048-byte byteslice starts at byte 2048, the
    # second byte of the 3-byte '€' (E2 82 AC) at bytes 2047-2049, leaving
    # an invalid sequence in the tail.
    log_tail = 'a' * 2047 + '€' + 'b' * 2046
    supervisor = FakeSupervisor.new('qwen4' => { state: 'failed', log_tail: log_tail })
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    qwen4 = JSON.parse(read_body(body))['backends'].find { |b| b['backend'] == 'qwen4' }
    assert qwen4['log_tail'].valid_encoding?, 'truncated log_tail must be valid UTF-8'
    # Scrubbing replaces each leftover continuation byte with U+FFFD (3 bytes),
    # so the byte count grows past LOG_TAIL_MAX; the payload stays valid JSON.
    assert_equal '��' + 'b' * 2046, qwen4['log_tail']
  end

  def test_control_status_missing_or_unknown_phase_fields_do_not_crash
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'inactive', 'active' => false }] }
    end
    cases = [
      [{ port: 9130 }, nil, [], nil], # no :state/:journal/:phase_since
      [{ state: 'mysterious', journal: 'not-an-array', phase_since: 'soon' }, nil, [], nil],
      [{ state: 'waiting_ready', journal: [{ ts: 1, step: 'waiting_ready' }], phase_since: nil },
       'waiting_ready', [{ 'ts' => 1, 'step' => 'waiting_ready' }], nil]
    ]
    cases.each do |info, phase, journal, phase_since|
      supervisor = FakeSupervisor.new('qwen4' => info)
      server = build_server(supervisor: supervisor, server_handler: bridge)
      status, _headers, body = server.call(env_for('/control/status'))
      assert_equal 200, status, info.inspect
      qwen4 = JSON.parse(read_body(body))['backends'].find { |b| b['backend'] == 'qwen4' }
      assert_equal phase, qwen4['phase'], info.inspect
      assert_equal journal, qwen4['journal'], info.inspect
      assert_equal phase_since, qwen4['phase_since'], info.inspect
      assert_nil qwen4['phase_elapsed'], info.inspect
      assert_nil qwen4['log_tail'], info.inspect
    end
  end

  def test_control_status_non_hash_supervisor_table_is_unchanged
    bridge = ->(_action, _backend, _confirm) { { ok: true, action: 'status', backends: [] } }
    supervisor = FakeSupervisor.new
    def supervisor.statuses; []; end
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    # HF17 adds `queued`, P5-D9 `publisher_reachable`, issue #31 `loop_guard`.
    assert_equal({ 'ok' => true, 'action' => 'status', 'backends' => [], 'queued' => 0,
                   'publisher_reachable' => false, 'metrics_backend' => nil,
                   'serving_backend' => nil, 'metrics_backend_mismatch' => false,
                   'loop_guard' => { 'enabled' => true, 'ingress' => 'idle', 'egress' => 'idle',
                                    'attribution' => { 'limit' => 50, 'tracked' => 0, 'overflow' => 0 } } },
                  JSON.parse(read_body(body)))
  end

  # P5-D9: /control/status must report publisher_reachable from the active
  # engine's supervisor state (`ready`), never by probing the router's own port.
  def test_control_status_publisher_reachable_true_when_mounted_engine_is_ready
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true }] }
    end
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130 })
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    assert_equal true, JSON.parse(read_body(body))['publisher_reachable']
  end

  def test_control_status_publisher_reachable_false_when_no_mounted_engine
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'inactive', 'active' => false }] }
    end
    [FakeSupervisor.new, FakeSupervisor.new('qwen4' => { state: 'starting', port: 9130 })].each do |supervisor|
      server = build_server(supervisor: supervisor, server_handler: bridge)
      status, _headers, body = server.call(env_for('/control/status'))
      assert_equal 200, status
      assert_equal false, JSON.parse(read_body(body))['publisher_reachable']
    end
  end

  def test_control_status_without_supervisor_table_is_unchanged
    bridge = ->(_action, _backend, _confirm) { { ok: true, action: 'status', backends: [] } }
    supervisor = FakeSupervisor.new
    def supervisor.statuses; raise 'not implemented'; end
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    # HF17 adds `queued`, P5-D9 `publisher_reachable`, issue #31 `loop_guard`.
    assert_equal({ 'ok' => true, 'action' => 'status', 'backends' => [], 'queued' => 0,
                   'publisher_reachable' => false, 'metrics_backend' => nil,
                   'serving_backend' => nil, 'metrics_backend_mismatch' => false,
                   'loop_guard' => { 'enabled' => true, 'ingress' => 'idle', 'egress' => 'idle',
                                    'attribution' => { 'limit' => 50, 'tracked' => 0, 'overflow' => 0 } } },
                  JSON.parse(read_body(body)))
  end

  def test_unknown_model_without_mounted_engine_is_503
    server = build_server
    status, _headers, body = server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"ghost"}'))
    assert_equal 503, status
    assert_equal({ 'error' => 'model_not_loaded', 'code' => 'model_not_loaded' }, JSON.parse(read_body(body)))
  end

  def test_busy_strict_refuses_when_another_model_is_mounted
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder, busy_strict: true)
    status, _headers, body = server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 409, status
    assert_equal({ 'error' => 'busy', 'code' => 'busy' }, JSON.parse(read_body(body)))
    assert_empty forwarder.calls, 'busy must stop nothing and forward nothing'
  end

  # --- HF14: /control/settings (GET state, PUT hot-toggle + persistence) ---

  def test_control_settings_get_returns_flags
    server = build_server(busy_strict: true)
    status, _headers, body = server.call(env_for('/control/settings'))
    assert_equal 200, status
    assert_equal({ 'busy_strict' => true, 'auto_switch' => false, 'default_engine' => nil,
                   'catalog' => %w[muse qwen4], 'loop_guard_enabled' => true,
                   'loop_guard_threshold' => 15, 'loop_guard_similarity' => 0.9 },
                 JSON.parse(read_body(body)))
  end

  def test_control_settings_put_changes_flags_hot_and_persists
    persisted = []
    server = build_server(settings_persist: ->(flags) { persisted << flags })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                 body: '{"busy_strict":true,"auto_switch":true}'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    assert_equal true, parsed['busy_strict']
    assert_equal true, parsed['auto_switch']
    # runtime applied: a follow-up GET reflects the new values
    _s, _h, body2 = server.call(env_for('/control/settings'))
    assert_equal({ 'busy_strict' => true, 'auto_switch' => true, 'default_engine' => nil,
                   'catalog' => %w[muse qwen4], 'loop_guard_enabled' => true,
                   'loop_guard_threshold' => 15, 'loop_guard_similarity' => 0.9 },
                 JSON.parse(read_body(body2)))
    assert_equal([{ busy_strict: true, auto_switch: true }], persisted)
  end

  def test_control_settings_get_returns_default_engine_and_catalog
    server = build_server(default_engine: 'qwen4')
    status, _headers, body = server.call(env_for('/control/settings'))
    assert_equal 200, status
    assert_equal({ 'busy_strict' => false, 'auto_switch' => false, 'default_engine' => 'qwen4',
                   'catalog' => %w[muse qwen4], 'loop_guard_enabled' => true,
                   'loop_guard_threshold' => 15, 'loop_guard_similarity' => 0.9 },
                 JSON.parse(read_body(body)))
    server = build_server
    status, _headers, body = server.call(env_for('/control/settings'))
    assert_equal 200, status
    assert_equal({ 'busy_strict' => false, 'auto_switch' => false, 'default_engine' => nil,
                   'catalog' => %w[muse qwen4], 'loop_guard_enabled' => true,
                   'loop_guard_threshold' => 15, 'loop_guard_similarity' => 0.9 },
                 JSON.parse(read_body(body)))
  end

  def test_control_settings_get_normalizes_empty_default_engine_to_nil
    server = build_server(default_engine: '')
    status, _headers, body = server.call(env_for('/control/settings'))
    assert_equal 200, status
    assert_nil JSON.parse(read_body(body))['default_engine']
  end

  def test_control_settings_put_default_engine_returns_full_shape_and_persists
    persisted = []
    server = build_server(settings_persist: ->(changes) { persisted << changes })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                  body: '{"default_engine":"qwen4"}'))
    assert_equal 200, status
    assert_equal({ 'busy_strict' => false, 'auto_switch' => false, 'default_engine' => 'qwen4',
                   'catalog' => %w[muse qwen4], 'loop_guard_enabled' => true,
                   'loop_guard_threshold' => 15, 'loop_guard_similarity' => 0.9 },
                 JSON.parse(read_body(body)))
    assert_equal([{ default_engine: 'qwen4' }], persisted)
    _s, _h, body2 = server.call(env_for('/control/settings'))
    assert_equal 'qwen4', JSON.parse(read_body(body2))['default_engine']
  end

  def test_control_settings_put_default_engine_clears_on_null_empty_and_blank
    [nil, '', '   '].each do |clearing|
      persisted = []
      server = build_server(default_engine: 'qwen4', settings_persist: ->(c) { persisted << c })
      status, _headers, = server.call(env_for('/control/settings', method: 'PUT',
                                              body: JSON.generate({ 'default_engine' => clearing })))
      assert_equal 200, status, clearing.inspect
      assert_equal([{ default_engine: '' }], persisted, clearing.inspect)
      _s, _h, body = server.call(env_for('/control/settings'))
      assert_nil JSON.parse(read_body(body))['default_engine'], clearing.inspect
    end
  end

  def test_control_settings_put_default_engine_unknown_is_400_and_unchanged
    persisted = []
    server = build_server(default_engine: 'muse', settings_persist: ->(c) { persisted << c })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                  body: '{"default_engine":"ghost"}'))
    assert_equal 400, status
    assert_equal({ 'error' => 'invalid settings', 'code' => 'invalid_settings' }, JSON.parse(read_body(body)))
    assert_empty persisted
    _s, _h, body2 = server.call(env_for('/control/settings'))
    assert_equal 'muse', JSON.parse(read_body(body2))['default_engine']
  end

  def test_control_settings_put_default_engine_forbidden_chars_are_400
    persisted = []
    server = build_server(settings_persist: ->(c) { persisted << c })
    ['qwen4,muse', "q'wen4", 'qwen4"', "qwen4\n", "qwen4\r"].each do |bad|
      status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                    body: JSON.generate({ 'default_engine' => bad })))
      assert_equal 400, status, bad.inspect
      assert_equal({ 'error' => 'invalid settings', 'code' => 'invalid_settings' }, JSON.parse(read_body(body)))
    end
    assert_empty persisted
  end

  def test_control_settings_put_default_engine_wrong_types_are_400
    persisted = []
    server = build_server(settings_persist: ->(c) { persisted << c })
    [123, true, ['qwen4'], { 'name' => 'qwen4' }].each do |bad|
      status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                    body: JSON.generate({ 'default_engine' => bad })))
      assert_equal 400, status, bad.inspect
      assert_equal({ 'error' => 'invalid settings', 'code' => 'invalid_settings' }, JSON.parse(read_body(body)))
    end
    assert_empty persisted
  end

  def test_control_settings_put_default_engine_trimmed_and_unknown_keys_ignored
    persisted = []
    server = build_server(settings_persist: ->(c) { persisted << c })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                  body: '{"default_engine":"  qwen4  ","bogus":1}'))
    assert_equal 200, status
    assert_equal 'qwen4', JSON.parse(read_body(body))['default_engine']
    assert_equal([{ default_engine: 'qwen4' }], persisted)
  end

  def test_control_settings_put_mixed_invalid_persists_and_mutates_nothing
    persisted = []
    server = build_server(busy_strict: false, default_engine: 'muse',
                          settings_persist: ->(c) { persisted << c })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                  body: '{"busy_strict":true,"default_engine":"ghost"}'))
    assert_equal 400, status
    assert_equal({ 'error' => 'invalid settings', 'code' => 'invalid_settings' }, JSON.parse(read_body(body)))
    assert_empty persisted
    _s, _h, body2 = server.call(env_for('/control/settings'))
    parsed = JSON.parse(read_body(body2))
    assert_equal false, parsed['busy_strict']
    assert_equal 'muse', parsed['default_engine']
  end

  def test_control_settings_put_toggle_only_leaves_default_engine_alone
    persisted = []
    server = build_server(default_engine: 'qwen4', settings_persist: ->(c) { persisted << c })
    status, = server.call(env_for('/control/settings', method: 'PUT', body: '{"busy_strict":true}'))
    assert_equal 200, status
    assert_equal([{ busy_strict: true }], persisted)
    _s, _h, body = server.call(env_for('/control/settings'))
    assert_equal 'qwen4', JSON.parse(read_body(body))['default_engine']
  end

  def test_control_settings_put_noop_bodies_do_not_persist
    persisted = []
    server = build_server(default_engine: 'qwen4', settings_persist: ->(c) { persisted << c })
    ['{}', '{"auto_switch":null,"busy_strict":null}'].each do |body_text|
      status, _headers, body = server.call(env_for('/control/settings', method: 'PUT', body: body_text))
      assert_equal 200, status, body_text
      parsed = JSON.parse(read_body(body))
      assert_equal false, parsed['busy_strict'], body_text
      assert_equal 'qwen4', parsed['default_engine'], body_text
    end
    assert_empty persisted
  end

  def test_control_settings_put_persist_failure_leaves_all_state_unchanged
    server = build_server(default_engine: 'muse',
                          settings_persist: ->(_changes) { raise Citri::Dashboard::Config::Error, 'read-only' })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                  body: '{"busy_strict":true,"auto_switch":true,"default_engine":"qwen4"}'))
    assert_equal 500, status
    assert_equal({ 'error' => 'conf write failed', 'code' => 'conf_write_failed' }, JSON.parse(read_body(body)))
    _s, _h, body2 = server.call(env_for('/control/settings'))
    assert_equal({ 'busy_strict' => false, 'auto_switch' => false, 'default_engine' => 'muse',
                   'catalog' => %w[muse qwen4], 'loop_guard_enabled' => true,
                   'loop_guard_threshold' => 15, 'loop_guard_similarity' => 0.9 },
                 JSON.parse(read_body(body2)))
  end

  def test_control_settings_loop_guard_round_trip_validation_and_persistence
    persisted = []
    server = build_server(settings_persist: ->(changes) { persisted << changes })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT', body: JSON.generate(
      loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95)))
    assert_equal 200, status
    settings = JSON.parse(read_body(body))
    assert_equal false, settings['loop_guard_enabled']
    assert_equal 42, settings['loop_guard_threshold']
    assert_equal 0.95, settings['loop_guard_similarity']
    assert_equal [{ loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95 }], persisted

    [
      { loop_guard_enabled: 'true' }, { loop_guard_threshold: 0 },
      { loop_guard_threshold: '15' }, { loop_guard_similarity: 0 }, { loop_guard_similarity: 1.5 }
    ].each do |invalid|
      status, _headers, body = server.call(env_for('/control/settings', method: 'PUT', body: JSON.generate(invalid)))
      assert_equal 400, status, invalid.inspect
      assert_equal 'invalid_settings', JSON.parse(read_body(body))['code']
    end
    assert_equal 1, persisted.length
  end

  # Contract lock (15-03): deliberate overlap with the round-trip test above —
  # the single-callback promise for the 3-field batch is pinned here too. Do
  # NOT merge/delete; the round-trip test stays as-is.
  def test_control_settings_put_loop_guard_three_fields_persists_in_one_call
    persisted = []
    server = build_server(settings_persist: ->(changes) { persisted << changes })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT', body: JSON.generate(
      loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95)))
    assert_equal 200, status
    assert_equal 1, persisted.length, 'whole loop-guard batch must reach settings_persist in one call'
    assert_equal({ loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95 },
                 persisted.first)
    _s, _h, get_body = server.call(env_for('/control/settings'))
    settings = JSON.parse(read_body(get_body))
    assert_equal false, settings['loop_guard_enabled']
    assert_equal 42, settings['loop_guard_threshold']
    assert_equal 0.95, settings['loop_guard_similarity']
  end

  def test_control_settings_loop_guard_persistence_failure_does_not_mutate
    server = build_server(settings_persist: ->(_changes) { raise Citri::Dashboard::Config::Error, 'read-only' })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT', body: JSON.generate(loop_guard_threshold: 42)))
    assert_equal 500, status
    assert_equal({ 'error' => 'conf write failed', 'code' => 'conf_write_failed' }, JSON.parse(read_body(body)))
    _status, _headers, get_body = server.call(env_for('/control/settings'))
    settings = JSON.parse(read_body(get_body))
    assert_equal true, settings['loop_guard_enabled']
    assert_equal 15, settings['loop_guard_threshold']
    assert_equal 0.9, settings['loop_guard_similarity']
  end

  def test_control_settings_put_without_json_is_415
    server = build_server
    env = env_for('/control/settings', method: 'PUT', body: 'busy_strict=true')
    env['CONTENT_TYPE'] = 'text/plain'
    status, _headers, body = server.call(env)
    assert_equal 415, status
    assert_equal({ 'error' => 'unsupported media type', 'code' => 'unsupported_media_type' },
                 JSON.parse(read_body(body)))
  end

  def test_control_settings_persistence_refusal_maps_to_500
    server = build_server(busy_strict: false,
                          settings_persist: ->(_flags) { raise Citri::Dashboard::Config::Error, 'no write permission' })
    status, _headers, body = server.call(env_for('/control/settings', method: 'PUT',
                                                  body: '{"busy_strict":true}'))
    assert_equal 500, status
    assert_equal({ 'error' => 'conf write failed', 'code' => 'conf_write_failed' }, JSON.parse(read_body(body)))
    _s, _h, body2 = server.call(env_for('/control/settings'))
    assert_equal false, JSON.parse(read_body(body2))['busy_strict'], '500 must not mutate runtime state'
  end

  def test_control_settings_unauthenticated_is_401
    server = build_server(session: ->(_env) { false })
    %w[GET PUT].each do |method|
      status, = server.call(env_for('/control/settings', method: method, body: '{}'))
      assert_equal 401, status, method
    end
  end

  # --- HF14: auto_switch reroutes requests behaviorally ---

  def test_auto_switch_routes_request_to_requested_engine
    forwarder = FakeForwarder.new
    supervisor = SwitchRecordingSupervisor.new(
      { 'qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] },
        'muse' => { state: 'stopped', port: nil, models: ['muse'] } },
      { 'muse' => 9123 }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder, auto_switch: true)
    status, = server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 200, status
    assert_equal ['muse'], supervisor.switches, 'auto_switch must switch to the requested engine'
    call = forwarder.calls.fetch(0)
    assert_equal 9123, call[:port], 'request must be served by the switched engine'
  end

  def test_auto_switch_off_keeps_fallback_routing
    forwarder = FakeForwarder.new
    supervisor = SwitchRecordingSupervisor.new(
      { 'qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] },
        'muse' => { state: 'stopped', port: nil, models: ['muse'] } },
      { 'muse' => 9123 }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder, auto_switch: false)
    status, = server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 200, status
    assert_empty supervisor.switches, 'auto_switch off must not switch engines'
    assert_equal 9130, forwarder.calls.fetch(0)[:port], 'mounted engine serves the fallback'
  end

  # --- /metrics + /metrics/stream relay to the active engine port ---

  def test_metrics_relay_to_mounted_engine_port
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    server.call(env_for('/metrics'))
    server.call(env_for('/metrics/stream'))
    assert_equal [{ host: '127.0.0.1', port: 9130, path: '/metrics', method: 'GET', body: nil, stream: false },
                  { host: '127.0.0.1', port: 9130, path: '/metrics/stream', method: 'GET', body: nil, stream: true }],
                 forwarder.calls
  end

  # --- 10-02: serving selection (last routed), overlay, degraded 200 ---

  def test_metrics_serves_last_routed_backend_not_mounted
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] },
      'muse' => { state: 'ready', port: 9123, models: ['muse'] }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 9123, forwarder.calls.fetch(0)[:port]
    server.call(env_for('/metrics'))
    server.call(env_for('/metrics/stream'))
    assert_equal [9123, 9123], forwarder.calls.last(2).map { |c| c[:port] }
  end

  def test_metrics_overlay_adds_instance_serving_engine_state_and_lost
    snap = '{"engine":{},"live":null,"requests":[],"totals":{},"stats":{},' \
           '"finish_counts":{},"requests_kept":0}'
    forwarder = FakeForwarder.new([200, { 'content-type' => 'application/json' }, [snap]])
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: 1767000000, phase_since: 1767000001,
                   models: ['qwen3-32b'], lost_total: 1,
                   lost: [{ at: 1767000500, backend: 'qwen4', pid: 111, port: 9129,
                            started_at: 1767000000, in_flight: 1, reason: 'engine_exited',
                            id: nil, prompt_tokens: nil }] }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    status, _headers, body = server.call(env_for('/metrics'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    assert_equal({ 'backend' => 'qwen4', 'pid' => nil, 'port' => 9130, 'started_at' => 1767000000 },
                 parsed['instance'])
    assert_equal 'qwen4', parsed['serving_backend']
    assert_equal 'ready', parsed['engine_state']
    assert_equal 1767000001, parsed['phase_since']
    assert_equal 1, parsed['lost']['total']
    assert_equal 1, parsed['lost']['events'].size
    assert_equal 'engine_exited', parsed['lost']['events'].first['reason']
    assert_equal [], parsed['requests'], 'Recorder keys preserved'
    assert_equal 0, parsed['requests_kept']
  end

  def test_metrics_overlay_instance_uses_supervisor_pid_and_passes_through_bad_json
    snap = '{"engine":{},"live":null,"requests":[],"totals":{},"stats":{},' \
           '"finish_counts":{},"requests_kept":0}'
    forwarder = FakeForwarder.new([200, { 'content-type' => 'application/json' }, [snap]])
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, pid: 4242, started_at: 1767000000,
                   phase_since: 1767000001, models: ['qwen3-32b'], lost_total: 0, lost: [] }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    _status, _headers, body = server.call(env_for('/metrics'))
    assert_equal 4242, JSON.parse(read_body(body))['instance']['pid']

    forwarder = FakeForwarder.new([200, { 'content-type' => 'application/json' }, ['not-json']])
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    status, _headers, body = server.call(env_for('/metrics'))
    assert_equal 200, status
    assert_equal 'not-json', read_body(body), 'non-JSON upstream passes through byte-identical'
  end

  def test_metrics_overlay_reports_metrics_backend_and_mismatch_when_not_mounted
    snap = '{"engine":{},"live":null,"requests":[],"totals":{},"stats":{},' \
           '"finish_counts":{},"requests_kept":0}'
    forwarder = FakeForwarder.new([200, { 'content-type' => 'application/json' }, [snap]])
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: 1767000000, phase_since: 1767000001,
                   models: ['qwen3-32b'] },
      'muse' => { state: 'ready', port: 9123, started_at: 1767000000, phase_since: 1767000001,
                  models: ['muse'] }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    _status, _headers, body = server.call(env_for('/metrics'))
    parsed = JSON.parse(read_body(body))
    assert_equal 'muse', parsed['metrics_backend']
    assert_equal 'muse', parsed['serving_backend']
    assert_equal true, parsed['metrics_backend_mismatch'],
                 'metrics relayed from the last routed engine, not the mounted one'
  end

  def test_metrics_overlay_mismatch_false_when_metrics_source_is_mounted
    snap = '{"engine":{},"live":null,"requests":[],"totals":{},"stats":{},' \
           '"finish_counts":{},"requests_kept":0}'
    forwarder = FakeForwarder.new([200, { 'content-type' => 'application/json' }, [snap]])
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: 1767000000, phase_since: 1767000001,
                   models: ['qwen3-32b'] },
      'muse' => { state: 'ready', port: 9123, started_at: 1767000000, phase_since: 1767000001,
                  models: ['muse'] }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    _status, _headers, body = server.call(env_for('/metrics'))
    parsed = JSON.parse(read_body(body))
    assert_equal 'qwen4', parsed['metrics_backend']
    assert_equal 'qwen4', parsed['serving_backend']
    assert_equal false, parsed['metrics_backend_mismatch'],
                 'no routing yet: metrics fall back to the mounted engine'
  end

  def test_control_status_reports_metrics_backend_and_mismatch
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status', backends: [{ 'backend' => 'qwen4' }] }
    end
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: 1767000000, requests: 1 },
      'muse' => { state: 'ready', port: 9123, started_at: 1767000000, requests: 2 }
    )
    server = build_server(supervisor: supervisor, server_handler: bridge)
    _status, _headers, body = server.call(env_for('/control/status'))
    parsed = JSON.parse(read_body(body))
    assert_equal 'qwen4', parsed['metrics_backend']
    assert_equal 'qwen4', parsed['serving_backend']
    assert_equal false, parsed['metrics_backend_mismatch']
  end

  def test_metrics_degraded_200_when_no_engine_ready
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'restarting', port: nil, started_at: 1767000000, phase_since: 1767000001,
                   lost_total: 1,
                   lost: [{ at: 1767000500, backend: 'qwen4', pid: 111, port: 9129,
                            started_at: 1767000000, in_flight: 1, reason: 'engine_exited',
                            id: nil, prompt_tokens: nil }] }
    )
    server = build_server(supervisor: supervisor)
    status, _headers, body = server.call(env_for('/metrics'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    assert_equal({ 'model' => nil, 'max_context' => nil, 'images' => nil }, parsed['engine'])
    assert_nil parsed['live']
    assert_equal [], parsed['requests']
    assert_equal 0, parsed['requests_kept']
    assert_equal({}, parsed['totals'])
    assert_equal({}, parsed['stats'])
    assert_equal({}, parsed['finish_counts'])
    assert_nil parsed['instance']
    assert_nil parsed['serving_backend']
    assert_equal 'restarting', parsed['engine_state']
    assert_equal 1767000001, parsed['phase_since']
    assert_equal 1, parsed['lost']['total']
    assert_equal 1, parsed['lost']['events'].size
  end

  def test_metrics_stream_without_ready_engine_is_503
    server = build_server(supervisor: FakeSupervisor.new('qwen4' => { state: 'stopped', port: nil }))
    status, _headers, body = server.call(env_for('/metrics/stream'))
    assert_equal 503, status
    assert_equal({ 'error' => 'engine unavailable' }, JSON.parse(read_body(body)))
  end

  def test_stream_overlay_sink_transforms_snapshot_frames_only
    snap = { 'engine' => {}, 'live' => nil, 'requests' => [], 'totals' => {}, 'stats' => {},
             'finish_counts' => {}, 'requests_kept' => 0 }
    frames = "event: snapshot\n" \
             "data: #{JSON.generate(snap)}\n" \
             "data: not-json\n" \
             ": keepalive\n\n"
    forwarder = FakeForwarder.new([200, { 'content-type' => 'text/event-stream' },
                                   ->(out) { out.write(frames) }])
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: 1767000000, phase_since: 1767000001,
                   models: ['qwen3-32b'], lost_total: 0, lost: [] }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    status, _headers, body = server.call(env_for('/metrics/stream'))
    assert_equal 200, status
    out = FakeStream.new
    body.call(out)
    joined = out.writes.join
    assert_includes joined, "event: snapshot\n"
    assert_includes joined, "data: not-json\n"
    assert_includes joined, ": keepalive\n"
    data_line = joined.lines.find { |l| l.start_with?('data: ') && l.include?('serving_backend') }
    refute_nil data_line, 'snapshot data frame must be overlaid'
    parsed = JSON.parse(data_line.sub(/\Adata: /, '').strip)
    assert_equal 'qwen4', parsed['serving_backend']
    assert_equal 'ready', parsed['engine_state']
    assert_equal [], parsed['requests'], 'original snapshot keys preserved'
  end

  def test_stream_overlay_sink_reassembles_partial_chunks
    snap = { 'engine' => {}, 'live' => nil, 'requests' => [], 'totals' => {}, 'stats' => {},
             'finish_counts' => {}, 'requests_kept' => 0 }
    frame = "data: #{JSON.generate(snap)}\n"
    forwarder = FakeForwarder.new([200, { 'content-type' => 'text/event-stream' },
                                   ->(out) { out.write(frame[0, 12]); out.write(frame[12..]) }])
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: 1767000000, phase_since: 1767000001,
                   models: ['qwen3-32b'], lost_total: 0, lost: [] }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    _status, _headers, body = server.call(env_for('/metrics/stream'))
    out = FakeStream.new
    body.call(out)
    joined = out.writes.join
    data_line = joined.lines.find { |l| l.start_with?('data: ') }
    refute_nil data_line, 'partial chunks must be reassembled into one frame'
    assert_equal 'qwen4', JSON.parse(data_line.sub(/\Adata: /, '').strip)['serving_backend']
  end

  def test_note_live_only_for_busy_live_with_instance
    snap = { 'engine' => {}, 'live' => { 'busy' => true, 'id' => 'chatcmpl-1', 'prompt_tokens' => 42 },
             'requests' => [], 'totals' => {}, 'stats' => {}, 'finish_counts' => {},
             'requests_kept' => 0 }
    forwarder = FakeForwarder.new([200, { 'content-type' => 'application/json' }, [JSON.generate(snap)]])
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, started_at: 1767000000, phase_since: 1767000001,
                   models: ['qwen3-32b'], lost_total: 0, lost: [] }
    )
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    server.call(env_for('/metrics'))
    assert_equal [['qwen4', 'chatcmpl-1', 42]], supervisor.live_notes

    idle = snap.merge('live' => { 'busy' => false, 'id' => nil, 'prompt_tokens' => nil })
    forwarder = FakeForwarder.new([200, { 'content-type' => 'application/json' }, [JSON.generate(idle)]])
    server = build_server(supervisor: supervisor, forwarder: forwarder)
    server.call(env_for('/metrics'))
    assert_equal 1, supervisor.live_notes.size, 'busy == false must not call note_live'
  end

  def test_completion_brackets_in_flight_and_cut_on_503
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"qwen3-32b"}'))
    assert_equal ['qwen4'], supervisor.begun
    assert_equal [['qwen4', false]], supervisor.ended

    erroring = FakeForwarder.new([503, { 'content-type' => 'application/json' }, ['{"error":"engine unavailable"}']])
    server = build_server(supervisor: supervisor, forwarder: erroring)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"qwen3-32b"}'))
    assert_equal ['qwen4', 'qwen4'], supervisor.begun
    assert_equal [['qwen4', false], ['qwen4', true]], supervisor.ended
  end

  def test_completion_bracket_cut_true_when_forwarder_raises
    raising = Class.new do
      def forward(*_args, **_kwargs)
        raise StandardError, 'boom'
      end
    end.new
    supervisor = FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] })
    server = build_server(supervisor: supervisor, forwarder: raising)
    assert_raises(StandardError) do
      server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"qwen3-32b"}'))
    end
    assert_equal [['qwen4', true]], supervisor.ended
  end

  def test_control_status_supervisor_fields_expose_pid_and_started_at
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'qwen4', 'unit' => 'citri-qwen4.service', 'state' => 'active', 'active' => true }] }
    end
    supervisor = FakeSupervisor.new(
      'qwen4' => { state: 'ready', port: 9130, pid: 4242, started_at: 1767000000, requests: 5 }
    )
    server = build_server(supervisor: supervisor, server_handler: bridge)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    qwen4 = JSON.parse(read_body(body))['backends'].find { |b| b['backend'] == 'qwen4' }
    assert_equal 4242, qwen4['pid']
    assert_equal 1767000000, qwen4['started_at']
    assert_equal 9130, qwen4['port'], 'existing fields unchanged'
  end

  # --- HF17: router queued-requests counter -----------------------------------
  # Honest approximation of the queue: completions accepted but not finished
  # yet. The real queue lives engine-side (citri-core SLOT); this counter
  # cannot see it. Exposed via /control/status.

  def test_queued_count_starts_at_zero
    server = build_server
    assert_equal 0, server.queued_count
  end

  # Forwarder stand-in that blocks inside forward() until released, so the
  # queued counter can be observed while a completion is in flight.
  class BlockingForwarder
    def initialize(entered, release)
      @entered = entered
      @release = release
    end

    def forward(_port, _path, method:, headers: {}, body: nil, stream: false, host: '127.0.0.1')
      @entered.push(:in_flight)
      @release.pop
      [200, { 'content-type' => 'application/json' }, ['{"ok":true}']]
    end
  end

  def test_queued_count_increments_while_forward_in_flight_and_returns_to_zero
    entered = Queue.new
    release = Queue.new
    server = build_server(
      supervisor: FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] }),
      forwarder: BlockingForwarder.new(entered, release)
    )
    worker = Thread.new { server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"qwen3-32b"}')) }
    entered.pop             # forward is in flight
    assert_equal 1, server.queued_count
    release.push(:go)
    worker.join             # ensure ran; counter back to 0
    assert_equal 0, server.queued_count
  end

  def test_queued_count_exposed_on_control_status
    control = ->(_action, _backend, _confirm) { { ok: true } }
    server = build_server(
      supervisor: FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] }),
      server_handler: control
    )
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    assert_equal 0, JSON.parse(read_body(body))['queued']
  end

  def test_queued_count_returns_to_zero_on_refused_completions
    server = build_server(
      supervisor: FakeSupervisor.new('qwen4' => { state: 'ready', port: 9130, models: ['qwen3-32b'] }),
      busy_strict: true
    )
    server.call(env_for('/v1/chat/completions', method: 'POST', body: '{"model":"muse"}'))
    assert_equal 0, server.queued_count
  end

  # --- Forwarder: stream relay byte-for-byte ---

  FRAMES = [": keepalive\n\n", "data: {\"choices\":[]}\n\n", "data: [DONE]\n\n"].freeze

  def build_forwarder(frames, code: '200', headers: {}, **opts)
    upstream = FakeUpstream.new(frames, code: code, headers: headers)
    factory_opts = []
    factory = lambda { |host, port, open_timeout:, read_timeout:|
      factory_opts << { host: host, port: port, open_timeout: open_timeout, read_timeout: read_timeout }
      upstream
    }
    forwarder = Citri::Router::Forwarder.new(http_factory: factory)
    [forwarder, upstream, factory_opts]
  end

  def test_stream_relays_frames_byte_for_byte
    forwarder, upstream, factory_opts = build_forwarder(FRAMES)
    status, headers, body = forwarder.forward(9123, '/v1/chat/completions',
                                              method: 'POST', body: '{"model":"muse","stream":true}', stream: true)
    assert_equal 200, status
    assert_equal 'text/event-stream', headers['content-type']
    assert_equal 'no', headers['x-accel-buffering']
    refute_includes headers.keys, 'content-length'
    stream = FakeStream.new
    body.call(stream)
    assert_equal FRAMES, stream.writes # byte-for-byte, no re-framing
    assert stream.closed?
    assert_predicate upstream, :finished?
    assert_equal 9123, factory_opts.fetch(0)[:port]
    assert_equal 5, factory_opts.fetch(0)[:open_timeout]
    assert_equal 60, factory_opts.fetch(0)[:read_timeout]
    req = upstream.requests.fetch(0)
    assert_equal '/v1/chat/completions', req.path
    assert_equal '{"model":"muse","stream":true}', req.body
  end

  def test_buffered_relay_strips_hop_headers_and_never_sets_content_length
    forwarder, upstream, factory_opts = build_forwarder(['{"ok":true}'],
                                                         headers: { 'Content-Type' => 'application/json',
                                                                    'Content-Length' => '11',
                                                                    'Connection' => 'keep-alive' })
    status, headers, body = forwarder.forward(9123, '/v1/chat/completions',
                                              method: 'POST', body: '{"model":"muse"}')
    assert_equal 200, status
    assert_equal 'application/json', headers['content-type']
    refute_includes headers.keys, 'content-length'
    refute_includes headers.keys, 'connection'
    assert_equal 'no', headers['x-accel-buffering']
    assert_equal '{"ok":true}', read_body(body)
    assert_equal 600, factory_opts.fetch(0)[:read_timeout]
    assert_equal 5, factory_opts.fetch(0)[:open_timeout]
  end

  def test_buffered_upstream_500_maps_to_single_engine_unavailable_shape
    forwarder, = build_forwarder(['{"detail":"boom"}'], code: '500')
    status, _headers, body = forwarder.forward(9123, '/v1/chat/completions',
                                               method: 'POST', body: '{"model":"muse"}')
    assert_equal 503, status
    assert_equal({ 'error' => 'engine unavailable' }, JSON.parse(read_body(body)))
  end

  def test_loop_guard_ingress_annotates_fifth_similar_prompt_when_enabled
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder,
                          loop_guard_enabled: true, loop_guard_threshold: 5, loop_guard_similarity: 0.9)
    raw = JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'same prompt' }])
    4.times { server.call(env_for('/v1/chat/completions', method: 'POST', body: raw)) }
    refute_includes forwarder.calls.last[:body], Citri::Router::LoopGuard::LOOP_MESSAGE
    server.call(env_for('/v1/chat/completions', method: 'POST', body: raw))
    annotated = JSON.parse(forwarder.calls.last[:body])
    assert_equal({ 'role' => 'system', 'content' => Citri::Router::LoopGuard::LOOP_MESSAGE }, annotated['messages'].last)
  end

  def test_control_status_exposes_loop_guard_state_enabled_and_per_mode
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'active', 'active' => true }] }
    end
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, server_handler: bridge,
                          loop_guard_enabled: true, loop_guard_threshold: 3, loop_guard_similarity: 0.9)
    status, _headers, body = server.call(env_for('/control/status'))
    assert_equal 200, status
    parsed = JSON.parse(read_body(body))
    guard = parsed['loop_guard']
    assert_kind_of Hash, guard, '/control/status must expose loop_guard state (issue #31)'
    assert_equal true, guard['enabled']
    assert_equal 'idle', guard['ingress']
    assert_equal 'idle', guard['egress']

    raw = JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'same prompt' }])
    server.call(env_for('/v1/chat/completions', method: 'POST', body: raw))
    _status, _headers, body = server.call(env_for('/control/status'))
    guard = JSON.parse(read_body(body))['loop_guard']
    assert_equal 'idle', guard['ingress'], 'first turn: nothing similar in window yet'

    server.call(env_for('/v1/chat/completions', method: 'POST', body: raw))
    _status, _headers, body = server.call(env_for('/control/status'))
    guard = JSON.parse(read_body(body))['loop_guard']
    assert_equal 'warning', guard['ingress'], 'one similar turn in window => monitored, not yet triggered'

    server.call(env_for('/v1/chat/completions', method: 'POST', body: raw))
    _status, _headers, body = server.call(env_for('/control/status'))
    guard = JSON.parse(read_body(body))['loop_guard']
    assert_equal 'triggered', guard['ingress'], 'threshold reached => triggered'
  end

  # Issue #31 finding 1: egress state must be observable by driving a real
  # forwarded response — no instance_variable_get poking of the detector.
  def test_control_status_egress_state_reflects_a_real_forwarded_stream_stop
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'active', 'active' => true }] }
    end
    chunk = JSON.generate(choices: [{ delta: { tool_calls: [{ function: { name: 'lookup', arguments: '{}' } }] } }])
    frame = "data: #{chunk}\n\n"
    forwarder = FakeForwarder.new([200, { 'content-type' => 'text/event-stream' },
                                   ->(out) { 3.times { out.write(frame) } }])
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, server_handler: bridge, forwarder: forwarder, loop_guard_enabled: true)
    _status, _headers, relay = server.call(env_for('/v1/chat/completions', method: 'POST', body: JSON.generate(model: 'muse')))
    out = FakeStream.new
    relay.call(out)
    assert_equal 1, out.writes.count { |data| data.include?('data: [DONE]') }, 'stream was stopped by the guard'

    _status, _headers, body = server.call(env_for('/control/status'))
    guard = JSON.parse(read_body(body))['loop_guard']
    assert_equal 'triggered', guard['egress'], 'egress stop on a real forwarded stream is observable on /control/status'

    # Latch: an ordinary forwarded request after the stop must not walk the
    # state back to idle. The guard latches, so the per-request detector
    # never trips again; the stream relays untouched.
    server.call(env_for('/v1/chat/completions', method: 'POST', body: JSON.generate(model: 'muse')))
    _status, _headers, body = server.call(env_for('/control/status'))
    guard = JSON.parse(read_body(body))['loop_guard']
    assert_equal 'triggered', guard['egress'], 'egress triggered latches (issue #31: triggered once fired)'
  end

  def test_loop_guard_ingress_disabled_does_not_annotate_or_feed_window
    forwarder = FakeForwarder.new
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder, loop_guard_enabled: false, loop_guard_threshold: 2)
    raw = JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'same prompt' }])
    2.times { server.call(env_for('/v1/chat/completions', method: 'POST', body: raw)) }
    refute_includes forwarder.calls.last[:body], Citri::Router::LoopGuard::LOOP_MESSAGE
  end

  def test_loop_guard_egress_stream_writes_done_frame_and_closes_cleanly
    chunk = JSON.generate(choices: [{ delta: { tool_calls: [{ function: { name: 'lookup', arguments: '{}' } }] } }])
    frame = "data: #{chunk}\n\n"
    forwarder = FakeForwarder.new([200, { 'content-type' => 'text/event-stream' },
                                   ->(out) { 3.times { out.write(frame) } }])
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder, loop_guard_enabled: true)
    out = FakeStream.new
    _status, _headers, relay = server.call(env_for('/v1/chat/completions', method: 'POST', body: JSON.generate(model: 'muse')))
    relay.call(out)
    assert_equal 2, out.writes.count { |data| data.include?('tool_calls') }
    assert_equal 1, out.writes.count { |data| data.include?("'finish_reason' => 'stop'") || data.include?('"finish_reason":"stop"') }
    assert_equal 1, out.writes.count { |data| data.include?('data: [DONE]') }
  end

  def test_metrics_projection_marks_only_matching_guarded_request_and_live
    # Contract lock (plan 14-02 test 6): drives a real guarded request; the
    # RED evidence for R-63 comes from tests 1-4 below.
    forwarder = PathForwarder.new do |path, _body, _n|
      if path == '/v1/chat/completions'
        [200, { 'content-type' => 'application/json' }, [JSON.generate(id: 'chatcmpl-guarded', choices: [])]]
      else
        [200, { 'content-type' => 'application/json' },
         [JSON.generate(live: { id: 'chatcmpl-guarded', busy: true },
                        requests: [{ id: 'chatcmpl-guarded' }, { id: 'chatcmpl-other' }])]]
      end
    end
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder,
                          loop_guard_enabled: true, loop_guard_threshold: 1, loop_guard_similarity: 0.9)
    server.call(env_for('/v1/chat/completions', method: 'POST', body: JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'hi' }])))
    _status, _headers, body = server.call(env_for('/metrics'))
    parsed = JSON.parse(read_body(body))
    assert_equal true, parsed['live']['loop_guarded']
    assert_equal true, parsed['requests'][0]['loop_guarded']
    refute parsed['requests'][1].key?('loop_guarded')
    refute parsed.key?('loop_guarded')
  end

  # --- Phase 14: attribution by response request id (R-63/R-65) ---

  def test_interleaved_guarded_request_a_badged_while_live_unguarded_b_is_not
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'active', 'active' => true }] }
    end
    completion_ids = []
    forwarder = PathForwarder.new do |path, _body, _n|
      if path == '/v1/chat/completions'
        id = format('chatcmpl-req%d', completion_ids.size + 1)
        completion_ids << id
        [200, { 'content-type' => 'application/json' }, [JSON.generate(id: id, choices: [])]]
      else
        [200, { 'content-type' => 'application/json' },
         [JSON.generate(live: { id: 'chatcmpl-live-b', busy: true },
                        requests: [{ id: 'chatcmpl-live-b' },
                                   { id: completion_ids.last },
                                   { id: completion_ids.first }])]]
      end
    end
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, server_handler: bridge, forwarder: forwarder,
                          loop_guard_enabled: true, loop_guard_threshold: 2, loop_guard_similarity: 0.9)
    raw = JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'same prompt' }])
    server.call(env_for('/v1/chat/completions', method: 'POST', body: raw))
    server.call(env_for('/v1/chat/completions', method: 'POST', body: raw))
    assert_equal %w[chatcmpl-req1 chatcmpl-req2], completion_ids
    assert_includes forwarder.calls.last[:body], Citri::Router::LoopGuard::LOOP_MESSAGE, 'second request is guarded (annotated)'

    _status, _headers, body = server.call(env_for('/metrics'))
    parsed = JSON.parse(read_body(body))
    assert_equal 'chatcmpl-live-b', parsed['live']['id']
    refute parsed['live'].key?('loop_guarded'), 'live B is unguarded: never badged'
    refute parsed.key?('loop_guarded')
    rows = parsed['requests'].each_with_object({}) { |row, memo| memo[row['id']] = row }
    refute rows['chatcmpl-live-b'].key?('loop_guarded')
    refute rows['chatcmpl-req1'].key?('loop_guarded'), 'unguarded response id never recorded'
    assert_equal true, rows['chatcmpl-req2']['loop_guarded'], 'guarded A badged by its own response id'
  end

  def test_guarded_response_without_id_is_not_attributed_to_a_later_live_request
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'active', 'active' => true }] }
    end
    forwarder = PathForwarder.new do |path, _body, _n|
      if path == '/v1/chat/completions'
        [200, { 'content-type' => 'application/json' }, ['{"ok":true}']]
      else
        [200, { 'content-type' => 'application/json' },
         [JSON.generate(live: { id: 'chatcmpl-live-b', busy: true },
                        requests: [{ id: 'chatcmpl-live-b' }])]]
      end
    end
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, server_handler: bridge, forwarder: forwarder,
                          loop_guard_enabled: true, loop_guard_threshold: 2, loop_guard_similarity: 0.9)
    raw = JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'same prompt' }])
    server.call(env_for('/v1/chat/completions', method: 'POST', body: raw))
    server.call(env_for('/v1/chat/completions', method: 'POST', body: raw))

    _status, _headers, body = server.call(env_for('/metrics'))
    parsed = JSON.parse(read_body(body))
    refute parsed['live'].key?('loop_guarded'), 'unguarded live B never badged'
    refute parsed['requests'][0].key?('loop_guarded')
    refute parsed.key?('loop_guarded')

    _status, _headers, body = server.call(env_for('/control/status'))
    guard = JSON.parse(read_body(body))['loop_guard']
    assert_equal({ 'limit' => 50, 'tracked' => 0, 'overflow' => 0 }, guard['attribution'],
                 'guarded response without id records nothing')
  end

  def test_loop_guard_attribution_ring_is_bounded_with_observable_overflow
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'active', 'active' => true }] }
    end
    issued = []
    forwarder = PathForwarder.new do |path, _body, _n|
      if path == '/v1/chat/completions'
        id = format('chatcmpl-g%02d', issued.size + 1)
        issued << id
        [200, { 'content-type' => 'application/json' }, [JSON.generate(id: id, choices: [])]]
      else
        [200, { 'content-type' => 'application/json' },
         [JSON.generate(live: nil, requests: issued.reverse.map { |id| { id: id } })]]
      end
    end
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, server_handler: bridge, forwarder: forwarder,
                          loop_guard_enabled: true, loop_guard_threshold: 1, loop_guard_similarity: 0.9)
    body = JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'same prompt' }])
    old = $stderr
    $stderr = StringIO.new
    begin
      51.times { server.call(env_for('/v1/chat/completions', method: 'POST', body: body)) }
      err = $stderr.string
    ensure
      $stderr = old
    end
    assert_equal 51, issued.size
    assert(forwarder.calls.all? { |call| call[:path] == '/v1/chat/completions' })
    assert_equal 1, err.scan(/guarded-id cap \(50\)/).size, 'overflow warns exactly once'

    _status, _headers, body = server.call(env_for('/control/status'))
    guard = JSON.parse(read_body(body))['loop_guard']
    assert_equal({ 'limit' => 50, 'tracked' => 50, 'overflow' => 1 }, guard['attribution'])

    _status, _headers, body = server.call(env_for('/metrics'))
    parsed = JSON.parse(read_body(body))
    rows = parsed['requests'].each_with_object({}) { |row, memo| memo[row['id']] = row }
    refute rows['chatcmpl-g01'].key?('loop_guarded'), 'oldest evicted id loses its badge'
    (2..51).each do |n|
      assert_equal true, rows[format('chatcmpl-g%02d', n)]['loop_guarded'], "newest id g#{n} keeps its badge"
    end
  end

  def test_guarded_streaming_response_id_is_attributed_without_stealing_live
    forwarder = PathForwarder.new do |path, _body, _n|
      if path == '/v1/chat/completions'
        [200, { 'content-type' => 'text/event-stream' },
         lambda { |out|
           out.write("data: #{JSON.generate(id: 'chatcmpl-stream-a', choices: [{ delta: { content: 'hi' } }])}\n\n")
           out.write("data: [DONE]\n\n")
         }]
      else
        [200, { 'content-type' => 'application/json' },
         [JSON.generate(live: { id: 'chatcmpl-live-b', busy: true },
                        requests: [{ id: 'chatcmpl-live-b' }, { id: 'chatcmpl-stream-a' }])]]
      end
    end
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, forwarder: forwarder,
                          loop_guard_enabled: true, loop_guard_threshold: 1, loop_guard_similarity: 0.9)
    _status, _headers, relay = server.call(env_for('/v1/chat/completions', method: 'POST',
                                                   body: JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'hi' }])))
    relay.call(FakeStream.new)

    _status, _headers, body = server.call(env_for('/metrics'))
    parsed = JSON.parse(read_body(body))
    refute parsed['live'].key?('loop_guarded'), 'unguarded live B never badged by the streaming guard'
    rows = parsed['requests'].each_with_object({}) { |row, memo| memo[row['id']] = row }
    refute rows['chatcmpl-live-b'].key?('loop_guarded')
    assert_equal true, rows['chatcmpl-stream-a']['loop_guarded'], 'streaming guarded id attributed'
  end

  def test_fragmented_streaming_response_is_detected_and_stopped_end_to_end
    bridge = ->(_action, _backend, _confirm) do
      { ok: true, action: 'status',
        backends: [{ 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'active', 'active' => true }] }
    end
    chunk = JSON.generate(choices: [{ delta: { tool_calls: [{ function: { name: 'lookup', arguments: '{}' } }] } }])
    frame = "data: #{chunk}\n\n"
    half = frame.length / 2
    first = frame[0...half]
    second = frame[half..]
    forwarder = FakeForwarder.new([200, { 'content-type' => 'text/event-stream' },
                                   lambda { |out| 3.times { out.write(first); out.write(second) } }])
    supervisor = FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] })
    server = build_server(supervisor: supervisor, server_handler: bridge, forwarder: forwarder, loop_guard_enabled: true)
    _status, _headers, relay = server.call(env_for('/v1/chat/completions', method: 'POST', body: JSON.generate(model: 'muse')))
    out = FakeStream.new
    relay.call(out)
    assert_equal 1, out.writes.count { |data| data.include?('finish_reason') && data.include?('stop') }
    assert_equal 1, out.writes.count { |data| data.include?('data: [DONE]') }

    _status, _headers, body = server.call(env_for('/control/status'))
    guard = JSON.parse(read_body(body))['loop_guard']
    assert_equal 'triggered', guard['egress'], 'fragmented stop is observable on /control/status'
  end

  def test_client_epipe_closes_upstream_without_raising
    forwarder, upstream, = build_forwarder(FRAMES)
    _, _, body = forwarder.forward(9123, '/metrics/stream', stream: true)
    stream = FakeStream.new(limit: 1, error: Errno::EPIPE)
    body.call(stream) # must not raise (EPIPE recorded as the failed attempt)
    assert_equal FRAMES[0, 2], stream.writes # frame 1 written, EPIPE raised on frame 2's attempt
    assert_predicate upstream, :finished?
    assert stream.closed?
  end
end
