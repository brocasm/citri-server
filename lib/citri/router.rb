# frozen_string_literal: true

require 'json'
require_relative 'router/catalog'
require_relative 'router/ports'
require_relative 'router/supervisor'
require_relative 'router/forwarder'
require_relative 'router/session'
require_relative 'router/loop_guard'

module Citri
  module Router
    # Unified router (Phase 5, W2-T2/T3): one Rack app on the public port.
    # Named Server because Citri::Router is already a module (catalog/ports/
    # supervisor live inside it). Dispatch order: HostGuard -> Session
    # (login/logout + cookie-or-Bearer on every route; nil hook allows all) ->
    # /monitor* (delegate, unmodified PATH_INFO) -> /dashboard* (302 /monitor) ->
    # /control/* -> /metrics* (relay to the active engine port) -> /v1/* -> 404.
    # ponytail: /control/* delegates to the dashboard app until W2-T4 wires the
    # SupervisorRunner adapter (already planned there).
    class Server
      include Citri::Dashboard::RackSupport::HostGuard

      JSON_CONTENT_TYPE = /\Aapplication\/json\b/
      # Action body limit, same as the dashboard proxy (02-PLAN §3.5).
      MAX_ACTION_BODY = 1024
      # Settings body limit (HF14): same order as the action limit.
      MAX_SETTINGS_BODY = 1024
      # R-63: bounded ring of guarded response ids for /metrics attribution.
      LOOP_GUARD_IDS_LIMIT = 50
      # HF14: hot-mutable runtime flags. busy_strict gates cross-model 409s;
      # auto_switch makes /v1/chat/completions switch to the requested engine
      # instead of falling back to the mounted one.
      attr_accessor :busy_strict, :auto_switch
      attr_reader :loop_guard_enabled, :loop_guard_threshold, :loop_guard_similarity

      # HF17: completions accepted but not finished yet. Approximation of the
      # queue — the real queue lives engine-side (citri-core SLOT), which the
      # router cannot see. Read by /control/status.
      def queued_count
        @queued
      end

      def initialize(catalog:, supervisor:, dashboard:, forwarder: nil, server_handler: nil,
                     allowed_host: nil, busy_strict: false, auto_switch: false,
                     default_engine: nil, session: nil, settings_persist: nil,
                     engine_host: '127.0.0.1', loop_guard_enabled: true,
                     loop_guard_threshold: 15, loop_guard_similarity: 0.9)
        init_allowed_hosts(allowed_host)
        @catalog = catalog
        @supervisor = supervisor
        @dashboard = dashboard
        @forwarder = forwarder || Forwarder.new
        # W2-T4: /control/* is served by this injected handler (daemon bridge /
        # SupervisorRunner in production), never delegated to the dashboard app.
        @server_handler = server_handler
        # settings_persist is the injected conf writer (nil = no persistence,
        # tests); PUT /control/settings flips the flags and calls it.
        @busy_strict = busy_strict
        @auto_switch = auto_switch
        # '' (and nil) normalize to nil: GET never returns ''.
        @default_engine = default_engine.nil? || default_engine.to_s.empty? ? nil : default_engine
        @settings_persist = settings_persist
        @queued = 0
        @last_routed = nil
        # nil -> permissive allow-all hook (tests, T2 contract). Production
        # wiring passes a Session built from the conf (05-PLAN W2-T3); the token
        # is never read from ENV inside lib/ (Phase 4 no-env gate).
        @session = session || ->(_env) { nil }
        @engine_host = engine_host
        @loop_guard_enabled = loop_guard_enabled == true
        @loop_guard_threshold = loop_guard_threshold.to_i
        @loop_guard_similarity = loop_guard_similarity.to_f
        @loop_guard_ingress = LoopGuard::Ingress.new(threshold: @loop_guard_threshold, similarity: @loop_guard_similarity)
        @loop_guard_egress = LoopGuard::Egress.new
        @loop_guarded_ids = []
        @loop_guard_overflow = 0
        @loop_guard_overflow_warned = false
        @loop_guard_mutex = Mutex.new
      end

      def call(env)
        return host_guarded unless local_authority?(env['HTTP_HOST'])
        path = env['PATH_INFO'].to_s
        # Session owns /dashboard/login|logout and the deny responses; its hook
        # returns nil when the route is allowed (or auth is disabled), an Array
        # response when denied. A falsy hook return (false) is the legacy
        # T2 deny contract: it falls through to the pinned 401.
        denied = @session.call(env)
        return denied if denied.is_a?(Array)
        return unauthorized unless denied.nil?
        return @dashboard.call(env) if monitor_path?(path)
        return [302, { 'location' => '/monitor' }, []] if path == '/dashboard' || path == '/dashboard/'
        return relay_metrics(env, path) if path == '/metrics' || path == '/metrics/stream'
        return models_json if path == '/v1/models'
        return completions(env) if path == '/v1/chat/completions'
        return server_route(env, path) if path == '/control/status' || path == '/control/action' ||
                                           path == '/control/settings'
        not_found
      end

      private

      def monitor_path?(path)
        path == '/monitor' || path == '/monitor/' || path.start_with?('/monitor/')
      end

      def host_guarded
        [400, { 'content-type' => 'text/plain' },
         ["citri-server: requests to this endpoint are only served on a loopback Host (e.g. \"http://127.0.0.1\" or \"http://localhost\")\n"]]
      end

      def unauthorized
        json(401, { error: 'unauthorized', code: 'unauthorized' })
      end

      def not_implemented
        json(501, { error: 'not implemented' })
      end

      def unsupported_media_type
        json(415, { error: 'unsupported media type', code: 'unsupported_media_type' })
      end

      # /control/* (W2-T4): answered by the injected control handler — no more
      # delegation to the dashboard app. CSRF rule (P5-D7): /control/action is
      # same-origin fetch only — a JSON content type; anything else is refused.
      def server_route(env, path)
        if path == '/control/action' && !JSON_CONTENT_TYPE.match?(env['CONTENT_TYPE'].to_s)
          return unsupported_media_type
        end
        if path == '/control/settings'
          return settings_route(env)
        end
        return json(503, { error: 'control unavailable' }) if @server_handler.nil?

        if path == '/control/status'
          return [405, { 'content-type' => 'text/plain', 'allow' => 'GET, HEAD' }, ["Method Not Allowed\n"]] unless
            %w[GET HEAD].include?(env['REQUEST_METHOD'].to_s)

          reply = @server_handler.call('status', nil, nil)
          reply = enrich_status(reply)
          reply = reply.merge('queued' => @queued) if reply.is_a?(Hash)
          reply = reply.merge('publisher_reachable' => publisher_reachable?) if reply.is_a?(Hash)
          reply = reply.merge('metrics_backend' => metrics_backend,
                              'serving_backend' => serving_backend,
                              'metrics_backend_mismatch' => metrics_backend_mismatch?) if reply.is_a?(Hash)
          reply = reply.merge('loop_guard' => loop_guard_payload) if reply.is_a?(Hash)
        else # /control/action
          return [405, { 'content-type' => 'text/plain', 'allow' => 'POST' }, ["Method Not Allowed\n"]] unless
            env['REQUEST_METHOD'].to_s == 'POST'

          body = read_body(env['rack.input'])
          return json(413, { error: 'body too large' }) if body.bytesize > MAX_ACTION_BODY
          parsed = begin
            JSON.parse(body)
          rescue JSON::ParserError
            nil
          end
          # The handler decides action validity (it answers invalid_action with
          # its own code); the router only forwards a parsed JSON object.
          return json(400, { error: 'body must be a JSON object' }) unless parsed.is_a?(Hash)
          reply = @server_handler.call(parsed['action'], parsed['backend'], parsed['confirm'])
        end
        server_reply(reply)
      end

      # HF14 /control/settings: GET reads the runtime flags, PUT flips them
      # hot (runtime) and persists through the injected writer. Auth rides the
      # session hook like every other route; a JSON content type is required
      # on PUT (same CSRF rule as /control/action, P5-D7).
      def settings_route(env)
        case env['REQUEST_METHOD'].to_s
        when 'GET', 'HEAD'
          return json(200, settings_payload)
        when 'PUT'
          return unsupported_media_type unless JSON_CONTENT_TYPE.match?(env['CONTENT_TYPE'].to_s)

          body = read_body(env['rack.input'])
          return json(413, { error: 'body too large' }) if body.bytesize > MAX_SETTINGS_BODY
          parsed = begin
            JSON.parse(body)
          rescue JSON::ParserError
            nil
          end
          return json(400, { error: 'body must be a JSON object' }) unless parsed.is_a?(Hash)

          changes = {}
          busy = parsed['busy_strict']
          auto = parsed['auto_switch']
          if busy.nil? || [true, false].include?(busy)
            changes[:busy_strict] = busy unless busy.nil?
          else
            return json(400, { error: 'invalid settings', code: 'invalid_settings' })
          end
          if auto.nil? || [true, false].include?(auto)
            changes[:auto_switch] = auto unless auto.nil?
          else
            return json(400, { error: 'invalid settings', code: 'invalid_settings' })
          end
          if parsed.key?('loop_guard_enabled') && ![true, false].include?(parsed['loop_guard_enabled'])
            return json(400, { error: 'invalid settings', code: 'invalid_settings' })
          end
          if parsed.key?('loop_guard_threshold') &&
             (!parsed['loop_guard_threshold'].is_a?(Integer) || parsed['loop_guard_threshold'] < 1 || parsed['loop_guard_threshold'] > 1000)
            return json(400, { error: 'invalid settings', code: 'invalid_settings' })
          end
          if parsed.key?('loop_guard_similarity') &&
             (!parsed['loop_guard_similarity'].is_a?(Numeric) || parsed['loop_guard_similarity'] <= 0 || parsed['loop_guard_similarity'] > 1)
            return json(400, { error: 'invalid settings', code: 'invalid_settings' })
          end
          changes[:loop_guard_enabled] = parsed['loop_guard_enabled'] if parsed.key?('loop_guard_enabled')
          changes[:loop_guard_threshold] = parsed['loop_guard_threshold'] if parsed.key?('loop_guard_threshold')
          changes[:loop_guard_similarity] = parsed['loop_guard_similarity'] if parsed.key?('loop_guard_similarity')

          # default_engine: absent = unchanged; null = clear. A string must not
          # carry forbidden chars BEFORE trimming ('qwen4\n' would survive a
          # strip check); empty after trim = clear; otherwise it must be a
          # catalog name. Anything else = invalid.
          if parsed.key?('default_engine')
            value = parsed['default_engine']
            if value.nil?
              changes[:default_engine] = ''
            elsif value.is_a?(String)
              return json(400, { error: 'invalid settings', code: 'invalid_settings' }) if
                value.match?(/[,'"\r\n]/)
              stripped = value.strip
              if stripped.empty?
                changes[:default_engine] = ''
              elsif @catalog.key?(stripped)
                changes[:default_engine] = stripped
              else
                return json(400, { error: 'invalid settings', code: 'invalid_settings' })
              end
            else
              return json(400, { error: 'invalid settings', code: 'invalid_settings' })
            end
          end
          # Persist before mutating: a write failure must leave every runtime
          # field unchanged (previously flags were flipped first).
          if !changes.empty? && @settings_persist
            begin
              @settings_persist.call(changes)
            rescue StandardError => e
              warn("citri-server: settings persistence failed: #{e.message}")
              return json(500, { error: 'conf write failed', code: 'conf_write_failed' })
            end
          end
          @busy_strict = changes[:busy_strict] if changes.key?(:busy_strict)
          @auto_switch = changes[:auto_switch] if changes.key?(:auto_switch)
          if changes.key?(:default_engine)
            @default_engine = changes[:default_engine].empty? ? nil : changes[:default_engine]
          end
          @loop_guard_enabled = changes[:loop_guard_enabled] if changes.key?(:loop_guard_enabled)
          @loop_guard_threshold = changes[:loop_guard_threshold] if changes.key?(:loop_guard_threshold)
          @loop_guard_similarity = changes[:loop_guard_similarity] if changes.key?(:loop_guard_similarity)
          @loop_guard_ingress.reset if !@loop_guard_enabled
          @loop_guard_ingress = LoopGuard::Ingress.new(threshold: @loop_guard_threshold, similarity: @loop_guard_similarity)
          json(200, settings_payload)
        else
          [405, { 'content-type' => 'text/plain', 'allow' => 'GET, HEAD, PUT' }, ["Method Not Allowed\n"]]
        end
      end

      # 4-key settings shape (Phase 7): catalog names sorted; default_engine
      # is a catalog name or nil, never ''.
      def settings_payload
        { busy_strict: @busy_strict, auto_switch: @auto_switch,
          default_engine: @default_engine, catalog: @catalog.keys.map(&:to_s).sort,
          loop_guard_enabled: @loop_guard_enabled,
          loop_guard_threshold: @loop_guard_threshold,
          loop_guard_similarity: @loop_guard_similarity }
      end

      # Issue #31: loop-guard state on /control/status — enabled flag plus
      # per-mode state (idle|warning|triggered). Ingress warning = similar
      # turns in the window but not yet triggered; egress is idle|triggered.
      # R-63: `attribution` exposes the bounded guarded-id ring (limit /
      # tracked / overflow) so cap behavior is observable.
      def loop_guard_payload
        {
          'enabled' => @loop_guard_enabled,
          'ingress' => @loop_guard_ingress.state,
          'egress' => @loop_guard_egress.state,
          'attribution' => begin
            @loop_guard_mutex.synchronize do
              { 'limit' => LOOP_GUARD_IDS_LIMIT, 'tracked' => @loop_guarded_ids.size,
                'overflow' => @loop_guard_overflow }
            end
          rescue StandardError
            { 'limit' => LOOP_GUARD_IDS_LIMIT, 'tracked' => 0, 'overflow' => 0 }
          end
        }
      end

      # Supervisor fine-phase vocabulary (08-01): only these `:state` values
      # surface as `phase`; anything else (or a missing one) is `phase: nil`.
      SUPERVISOR_PHASES = %w[stopped stopping starting waiting_ready restarting ready failed].freeze
      # Supervisor-only entries bound their `log_tail` to the supervisor's own
      # LOG_TAIL_BYTES (already ≤ 2048 upstream; re-truncated here as a guard).
      LOG_TAIL_MAX = 2048

      # HF15: /control/status carries per-backend ip/port/requests/uptime.
      # Data path (b): the router already holds @supervisor (same process as
      # the daemon in production — serve wires both), so the payload is
      # enriched here instead of adding a SupervisorRunner.detail layer plus
      # a daemon merge. The control handler's own `backends` (allowlist order,
      # state) is kept; the supervisor table only adds what it knows.
      # Supervisor-only backends (e.g. `mock`) are appended, sorted by name.
      # A supervisor without a table leaves the payload untouched.
      def enrich_status(reply)
        table = supervisor_table
        return reply unless reply.is_a?(Hash) && table
        entries = reply['backends'] || reply[:backends]
        return reply unless entries.is_a?(Array)

        now = Time.now.to_i
        merged = entries.map do |entry|
          next entry unless entry.is_a?(Hash)

          name = entry['backend'] || entry[:backend]
          info = table[name]
          next entry unless info

          entry.merge(supervisor_fields(info, now))
        end
        known = entries.select { |e| e.is_a?(Hash) }.map { |e| e['backend'] || e[:backend] }
        merged += (table.keys - known).sort.map do |name|
          info = table[name]
          { 'backend' => name, 'unit' => nil, 'state' => derived_state(info[:state]),
            'active' => info[:state] == 'ready' }.merge(supervisor_fields(info, now))
        end
        if reply.key?('backends')
          reply.merge('backends' => merged)
        else
          reply.merge(backends: merged)
        end
      end

      # Phase-8 fields from a supervisor entry: ip/port/requests/uptime
      # (HF15, unchanged semantics) plus the fine `phase`, `phase_since`,
      # `phase_elapsed` (one shared `now`), `journal` (symbol->string keys,
      # passed through) and `log_tail` (failed only, bounded). All five new
      # keys are present on every enriched entry.
      def supervisor_fields(info, now)
        phase = SUPERVISOR_PHASES.include?(info[:state]) ? info[:state] : nil
        phase_since = info[:phase_since].is_a?(Numeric) ? info[:phase_since] : nil
        journal = info[:journal].is_a?(Array) ? info[:journal].map do |item|
          item.is_a?(Hash) ? item.transform_keys { |k| k.to_s } : item
        end : []
        log_tail = nil
        if phase == 'failed' && info[:log_tail].is_a?(String)
          tail = info[:log_tail].bytesize > LOG_TAIL_MAX ? info[:log_tail].byteslice(-LOG_TAIL_MAX..).scrub : info[:log_tail]
          log_tail = tail.empty? ? nil : tail
        end
        {
          'ip' => '127.0.0.1', # engine_argv binds webrick to 127.0.0.1 (P5-D5)
          'port' => info[:port],
          'pid' => info[:pid],
          'started_at' => info[:started_at],
          'requests' => info[:requests],
          'uptime' => info[:started_at] ? (now - info[:started_at]) : nil,
          'phase' => phase,
          'phase_since' => phase_since,
          'phase_elapsed' => phase_since.nil? ? nil : [now - phase_since, 0].max,
          'journal' => journal,
          'log_tail' => log_tail
        }
      end

      # Supervisor state -> daemon vocabulary, identical to
      # SupervisorRunner#state_of (active|activating|inactive|failed).
      def derived_state(state)
        case state
        when 'ready' then 'active'
        when 'starting', 'waiting_ready', 'restarting' then 'activating'
        when 'failed' then 'failed'
        else 'inactive'
        end
      end

      def supervisor_table
        return nil unless @supervisor.respond_to?(:statuses)

        table = @supervisor.statuses
        table.is_a?(Hash) ? table : nil
      rescue StandardError
        nil
      end

      # P5-D9: publisher_reachable = the active engine's supervisor state is
      # `ready` (readiness already TCP-probed by Supervisor#wait_ready; no
      # loopback self-probe false positive). No mounted backend -> false.
      def publisher_reachable?
        mounted = @supervisor.mounted
        mounted.is_a?(Array) && mounted[1].is_a?(Hash) && mounted[1][:state] == 'ready'
      rescue StandardError
        false
      end

      # Daemon reply -> HTTP status (02-PLAN §3.5 mapping, kept by W2-T4).
      # Handlers may reply with symbol or string keys; normalize once here.
      # Phase 17 (B8-S2): a non-empty daemon `error` string is preserved
      # verbatim (the toast must name the failing gem: "update failed: qwen4
      # (metadata_failed)"); failed/installed/restart keys pass through. Only
      # when no usable error string is given does the code fill `error`.
      def server_reply(reply)
        reply = reply.transform_keys(&:to_s) if reply.is_a?(Hash)
        return json(200, reply) if reply.is_a?(Hash) && reply['ok'] == true

        code = reply.is_a?(Hash) ? reply['code'].to_s : ''
        status = if code.start_with?('invalid_') then 400
                 elsif code == 'busy' then 409
                 elsif code == 'timeout' then 504
                 else 502
                 end
        if reply.is_a?(Hash) && reply['error'].is_a?(String) && !reply['error'].empty?
          json(status, reply)
        else
          json(status, reply.is_a?(Hash) ? reply.merge('error' => code) : { error: 'action failed' })
        end
      end

      def not_found
        json(404, { error: 'not found' })
      end

      def json(status, payload)
        [status,
         { 'content-type' => 'application/json; charset=utf-8',
           'cache-control' => 'no-store',
           'x-content-type-options' => 'nosniff' },
         [JSON.generate(payload)]]
      end

      # Union of every catalog's MODELS, no engine loaded (P5 must-haves).
      def models_json
        ids = @catalog.values.flat_map { |entry| entry[:models] || [] }.uniq
        json(200, { object: 'list', data: ids.map { |id| { id: id } } })
      end

      # One read of the request body, then routing (P5-D8):
      # strict busy -> 409; known model with its engine mounted -> that engine;
      # else the mounted engine serves it (fallback, warn); nothing mounted ->
      # 503 model_not_loaded. Auto-switch loads the requested engine: W3.
      def completions(env)
        @queued += 1 # ponytail: unsynchronized counter, single-process server; display metric only
        begin
        body = read_body(env['rack.input'])
        model = model_of(body)
        mounted = @supervisor.mounted # [name, entry] or nil
        _name, entry = mounted if mounted

        if entry && entry[:state] == 'ready' && @busy_strict && !model.nil? &&
           !(entry[:models] || []).include?(model)
          return json(409, { error: 'busy', code: 'busy' })
        end

        return json(503, { error: 'model_not_loaded', code: 'model_not_loaded' }) unless entry && entry[:port]

        backend = backend_for(model)
        target = backend && @supervisor.status(backend)
        if target && target[:state] == 'ready' && target[:port]
          return routed_forward(backend, target[:port], body, env)
        end

        # HF14 auto_switch: the requested model has its own engine but it is
        # not ready — switch to it (stop others, start it) and serve from the
        # switched engine. Off (default): the mounted engine keeps serving.
        if @auto_switch && backend && backend != mounted&.first
          reply = @supervisor.public_send(:switch, backend)
          if reply.is_a?(Hash) && reply[:ok] == true
            switched = @supervisor.status(backend)
            if switched && switched[:state] == 'ready' && switched[:port]
              return routed_forward(backend, switched[:port], body, env)
            end
          end
          warn("citri-server: auto_switch to #{backend.inspect} failed (#{reply.is_a?(Hash) ? reply[:code] : 'no reply'}); serving from mounted engine")
        end

        warn("citri-server: model #{model.inspect} not routed; served by mounted engine") unless
          model.nil? || (entry[:models] || []).include?(model)
        routed_forward(mounted&.first, entry[:port], body, env)
        ensure
        @queued -= 1
        end
      end

      # In-flight bracket around a routed forward: begin/end mirror the
      # supervisor's in-flight count (cut: on >=500 or upstream exception).
      def routed_forward(backend, port, body, env)
        body, guarded = prepare_loop_guard_request(body)
        count_routed(backend)
        begin_routed(backend)
        begin
          result = forward_to(port, body, env)
        rescue StandardError
          end_routed(backend, cut: true)
          raise
        end
        end_routed(backend, cut: result.is_a?(Array) && result[0].to_i >= 500)
        guard_egress(result, guarded: guarded)
      end

      # Returns [body, guarded]: `guarded` is true when the request was
      # detected as a repeated prompt and the body was annotated. The guard
      # flag rides along so attribution uses the response's own request id
      # (R-63), never the next live id.
      def prepare_loop_guard_request(body)
        return [body, false] unless @loop_guard_enabled

        guarded = @loop_guard_ingress.check(body)
        return [body, false] unless guarded

        [@loop_guard_ingress.annotate(body), true]
      rescue StandardError
        [body, false]
      end

      def guard_egress(result, guarded: false)
        status, headers, body = result
        return result unless @loop_guard_enabled

        detector = LoopGuard::Egress.new
        if body.respond_to?(:call)
          [status, headers, Kernel.proc do |out|
            sink = LoopGuard::LoopGuardSink.new(out, detector, @loop_guard_egress,
                                                on_id: guarded ? ->(id) { record_loop_guard_id(id) } : nil)
            begin
              body.call(sink)
              sink.finish
            rescue LoopGuard::Stopped
              nil
            end
          end]
        elsif body.is_a?(Array)
          joined = body.join
          stopped = detector.feed(joined) == :stop
          stopped ||= detector.finish == :stop unless stopped
          record_loop_guard_id(detector.request_id) if guarded && detector.request_id
          if stopped
            warn('citri-server: loop guard stopped a repeated engine response')
            @loop_guard_egress.mark_stopped
          end
          result # buffered responses are never altered (honest limit)
        else
          result
        end
      rescue StandardError
        result
      end

      # R-63: record a guarded response id in the bounded attribution ring.
      # String ids only (non-empty, <=256 bytes); dedupe moves to newest;
      # eviction past the 50 cap increments the overflow counter and warns
      # once. Best-effort: never raises into the relay path.
      def record_loop_guard_id(id)
        return nil unless id.is_a?(String) && !id.empty? && id.bytesize <= 256

        @loop_guard_mutex.synchronize do
          @loop_guarded_ids.delete(id)
          @loop_guarded_ids << id
          if @loop_guarded_ids.size > LOOP_GUARD_IDS_LIMIT
            @loop_guarded_ids.shift
            @loop_guard_overflow += 1
            unless @loop_guard_overflow_warned
              @loop_guard_overflow_warned = true
              warn("citri-server: loop guard guarded-id cap (#{LOOP_GUARD_IDS_LIMIT}) reached; oldest attribution dropped")
            end
          end
        end
        nil
      rescue StandardError
        nil
      end

      def begin_routed(backend)
        return unless @supervisor.respond_to?(:begin_request)

        @supervisor.begin_request(backend)
      rescue StandardError
        nil
      end

      def end_routed(backend, cut: false)
        return unless @supervisor.respond_to?(:end_request)

        @supervisor.end_request(backend, cut: cut)
      rescue StandardError
        nil
      end

      # HF15: the serving backend owns the count. Best-effort: a supervisor
      # stand-in without count_request never breaks routing.
      def count_routed(backend)
        return if backend.nil?
        @last_routed = backend
        return unless @supervisor.respond_to?(:count_request)

        @supervisor.count_request(backend)
      rescue StandardError
        nil
      end

      def supervisor_info(backend)
        return nil if backend.nil? || !@supervisor.respond_to?(:status)

        @supervisor.status(backend)
      rescue StandardError
        nil
      end

      # [backend, entry] that would serve now: last routed if ready+port,
      # else the mounted engine (port check only, as before).
      def serving
        info = supervisor_info(@last_routed)
        return [@last_routed, info] if info && info[:state] == 'ready' && info[:port]

        mounted = @supervisor.mounted
        return mounted if mounted.is_a?(Array) && mounted[0] && mounted[1].is_a?(Hash) && mounted[1][:port]

        nil
      rescue StandardError
        nil
      end

      def serving_backend
        serving&.first
      end

      # /metrics source backend: `serving` (last routed ready, else mounted).
      # `serving_backend` is the same read, so both always agree — the mismatch
      # flag is the signal, not a second lookup: it says the relayed counters
      # come from a backend that is not the mounted (default) engine.
      def metrics_backend
        serving&.first
      end

      def metrics_backend_mismatch?
        metrics_backend != mounted_backend
      end

      def mounted_backend
        pair = @supervisor.mounted
        pair.is_a?(Array) ? pair.first : nil
      rescue StandardError
        nil
      end

      # Additive snapshot projection (10-02 §A): instance only on a
      # ready+port match with the relayed port; lost from the supervisor.
      def metrics_overlay(backend, port)
        info = supervisor_info(backend)
        instance = if info && info[:state] == 'ready' && info[:port] == port
                     { 'backend' => backend.to_s, 'pid' => info[:pid], 'port' => info[:port],
                       'started_at' => info[:started_at] }
                   end
        {
          'instance' => instance,
          'serving_backend' => serving_backend,
          'metrics_backend' => backend,
          'metrics_backend_mismatch' => metrics_backend_mismatch?,
          'engine_state' => info && SUPERVISOR_PHASES.include?(info[:state]) ? info[:state] : nil,
          'phase_since' => info && info[:phase_since].is_a?(Numeric) ? info[:phase_since] : nil,
          'lost' => lost_payload(backend)
        }
      end

      def lost_payload(backend)
        info = supervisor_info(backend)
        return { 'total' => 0, 'events' => [] } unless info

        events = Array(info[:lost]).select { |e| e.is_a?(Hash) }.map { |e| loss_event_wire(e) }
        total = info.key?(:lost_total) ? info[:lost_total].to_i : events.size
        { 'total' => total, 'events' => events }
      end

      def loss_event_wire(e)
        {
          'at' => e[:at] || e['at'],
          'backend' => (e[:backend] || e['backend'])&.to_s,
          'pid' => e[:pid] || e['pid'],
          'port' => e[:port] || e['port'],
          'started_at' => e[:started_at] || e['started_at'],
          'in_flight' => e[:in_flight] || e['in_flight'],
          'reason' => (e[:reason] || e['reason'])&.to_s,
          'id' => e[:id] || e['id'],
          'prompt_tokens' => e[:prompt_tokens] || e['prompt_tokens']
        }
      end

      def apply_overlay(backend, port, snap)
        project_loop_guard(snap)
        overlay = metrics_overlay(backend, port)
        note_live(backend, snap['live']) if overlay['instance']
        snap.merge(overlay)
      end

      # R-63: badges come only from the guarded-id ring (recorded by
      # record_loop_guard_id from the guarded response's own request id).
      # Never adds or removes ids here — projection only.
      def project_loop_guard(snap)
        ids = @loop_guard_mutex.synchronize { @loop_guarded_ids.dup }
        return nil if ids.empty?

        live = snap['live']
        live['loop_guarded'] = true if live.is_a?(Hash) && ids.include?(live['id'])
        Array(snap['requests']).each do |request|
          next unless request.is_a?(Hash) && ids.include?(request['id'])

          request['loop_guarded'] = true
        end
        nil
      rescue StandardError
        nil
      end

      def note_live(backend, live)
        return unless live.is_a?(Hash) && live['busy'] == true
        return unless @supervisor.respond_to?(:note_live)

        @supervisor.note_live(backend, id: live['id'], prompt_tokens: live['prompt_tokens'])
      rescue StandardError
        nil
      end

      # Degraded /metrics (200) when no engine is ready+port: Recorder shape
      # with nulls, supervisor focus for engine_state/phase_since/lost.
      def degraded_metrics
        focus = focus_backend
        info = focus ? supervisor_info(focus) : nil
        {
          'engine' => { 'model' => nil, 'max_context' => nil, 'images' => nil },
          'live' => nil,
          'requests' => [],
          'requests_kept' => 0,
          'totals' => {},
          'stats' => {},
          'finish_counts' => {},
          'instance' => nil,
          'serving_backend' => nil,
          'metrics_backend' => nil,
          'metrics_backend_mismatch' => false,
          'engine_state' => info && SUPERVISOR_PHASES.include?(info[:state]) ? info[:state] : nil,
          'phase_since' => info && info[:phase_since].is_a?(Numeric) ? info[:phase_since] : nil,
          'lost' => focus ? lost_payload(focus) : { 'total' => 0, 'events' => [] }
        }
      end

      def focus_backend
        table = supervisor_table
        return nil unless table
        return @last_routed if @last_routed && table.key?(@last_routed)

        pair = table.find { |_name, entry| entry.is_a?(Hash) && entry[:lost_total].to_i > 0 }
        return pair.first if pair

        first = table.first
        first ? first.first : nil
      end

      # Catalog backend holding `model`, or nil when unknown.
      def backend_for(model)
        return nil if model.nil?
        @catalog.find { |_name, entry| (entry[:models] || []).include?(model) }&.first
      end

      def model_of(body)
        parsed = JSON.parse(body) rescue nil
        parsed.is_a?(Hash) ? parsed['model'] : nil
      end

      def forward_to(port, body, env)
        headers = {}
        value = env['CONTENT_TYPE'].to_s
        headers['content-type'] = value unless value.empty?
        @forwarder.forward(port, '/v1/chat/completions', method: 'POST',
                           headers: headers, body: body)
      end

      def relay_metrics(env, path)
        unless %w[GET HEAD].include?(env['REQUEST_METHOD'].to_s)
          return [405, { 'content-type' => 'text/plain', 'allow' => 'GET, HEAD' }, ["Method Not Allowed\n"]]
        end
        pair = serving
        if pair.nil? || !pair[1][:port]
          return json(503, { error: 'engine unavailable' }) if path == '/metrics/stream'

          return json(200, degraded_metrics)
        end
        backend, entry = pair

        upstream = path
        query = env['QUERY_STRING'].to_s
        upstream += "?#{query}" unless query.empty?
        if path == '/metrics/stream'
          status, headers, body = @forwarder.forward(entry[:port], upstream, method: env['REQUEST_METHOD'],
                                                      stream: true, host: @engine_host)
          return [status, headers, body] unless status.to_i == 200 && body.respond_to?(:call)

          [status, headers,
           Kernel.proc { |out| body.call(StreamOverlaySink.new(out, ->(snap) { apply_overlay(backend, entry[:port], snap) })) }]
        else
          status, headers, body = @forwarder.forward(entry[:port], upstream, method: env['REQUEST_METHOD'],
                                                      host: @engine_host)
          return [status, headers, body] if env['REQUEST_METHOD'].to_s == 'HEAD' || status.to_i != 200

          text = body.respond_to?(:join) ? body.join : body.to_s
          parsed = JSON.parse(text) rescue nil
          return [status, headers, body] unless parsed.is_a?(Hash)

          [status, headers, [JSON.generate(apply_overlay(backend, entry[:port], parsed))]]
        end
      end

      def read_body(input)
        input.respond_to?(:read) ? input.read.to_s : ''
      end
    end

    # SSE wrapper for /metrics/stream: buffers partial chunks, overlays
    # `data:` snapshot frames, re-emits everything else verbatim. Never
    # raises into the forwarder's relay.
    class StreamOverlaySink
      def initialize(out, overlay)
        @out = out
        @overlay = overlay
        @buf = +''
      end

      def write(chunk)
        @buf << chunk.to_s
        while (idx = @buf.index("\n"))
          emit(transform(@buf.slice!(0, idx + 1)))
        end
        chunk.to_s.bytesize
      end

      def flush
        @out.flush
      rescue StandardError
        nil
      end

      def close
        emit(transform(@buf)) unless @buf.empty?
        @buf = +''
        @out.close
      rescue StandardError
        nil
      end

      private

      def transform(line)
        return line unless line.start_with?('data:')

        parsed = JSON.parse(line.sub(/\Adata:\s?/, '')) rescue nil
        return line unless parsed.is_a?(Hash)

        merged = @overlay.call(parsed) rescue nil
        return line unless merged.is_a?(Hash)

        "data: #{JSON.generate(merged)}\n"
      end

      def emit(data)
        @out.write(data)
        @out.flush
      rescue StandardError
        nil
      end
    end
  end
end
