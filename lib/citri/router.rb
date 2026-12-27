# frozen_string_literal: true

require 'json'
require_relative 'router/catalog'
require_relative 'router/ports'
require_relative 'router/supervisor'
require_relative 'router/forwarder'
require_relative 'router/session'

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
      # HF14: hot-mutable runtime flags. busy_strict gates cross-model 409s;
      # auto_switch makes /v1/chat/completions switch to the requested engine
      # instead of falling back to the mounted one.
      attr_accessor :busy_strict, :auto_switch

      # HF17: completions accepted but not finished yet. Approximation of the
      # queue — the real queue lives engine-side (citri-core SLOT), which the
      # router cannot see. Read by /control/status.
      def queued_count
        @queued
      end

      def initialize(catalog:, supervisor:, dashboard:, forwarder: nil, server_handler: nil,
                     allowed_host: nil, busy_strict: false, auto_switch: false,
                     default_engine: nil, session: nil, settings_persist: nil,
                     engine_host: '127.0.0.1')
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
        # nil -> permissive allow-all hook (tests, T2 contract). Production
        # wiring passes a Session built from the conf (05-PLAN W2-T3); the token
        # is never read from ENV inside lib/ (Phase 4 no-env gate).
        @session = session || ->(_env) { nil }
        @engine_host = engine_host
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
          json(200, settings_payload)
        else
          [405, { 'content-type' => 'text/plain', 'allow' => 'GET, HEAD, PUT' }, ["Method Not Allowed\n"]]
        end
      end

      # 4-key settings shape (Phase 7): catalog names sorted; default_engine
      # is a catalog name or nil, never ''.
      def settings_payload
        { busy_strict: @busy_strict, auto_switch: @auto_switch,
          default_engine: @default_engine, catalog: @catalog.keys.map(&:to_s).sort }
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
      def server_reply(reply)
        reply = reply.transform_keys(&:to_s) if reply.is_a?(Hash)
        return json(200, reply) if reply.is_a?(Hash) && reply['ok'] == true

        code = reply.is_a?(Hash) ? reply['code'].to_s : ''
        status = if code.start_with?('invalid_') then 400
                 elsif code == 'busy' then 409
                 elsif code == 'timeout' then 504
                 else 502
                 end
        json(status, reply.is_a?(Hash) ? reply.merge('error' => code) : { error: 'action failed' })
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
          count_routed(backend)
          return forward_to(target[:port], body, env)
        end

        # HF14 auto_switch: the requested model has its own engine but it is
        # not ready — switch to it (stop others, start it) and serve from the
        # switched engine. Off (default): the mounted engine keeps serving.
        if @auto_switch && backend && backend != mounted&.first
          reply = @supervisor.public_send(:switch, backend)
          if reply.is_a?(Hash) && reply[:ok] == true
            switched = @supervisor.status(backend)
            if switched && switched[:state] == 'ready' && switched[:port]
              count_routed(backend)
              return forward_to(switched[:port], body, env)
            end
          end
          warn("citri-server: auto_switch to #{backend.inspect} failed (#{reply.is_a?(Hash) ? reply[:code] : 'no reply'}); serving from mounted engine")
        end

        warn("citri-server: model #{model.inspect} not routed; served by mounted engine") unless
          model.nil? || (entry[:models] || []).include?(model)
        count_routed(mounted&.first)
        forward_to(entry[:port], body, env)
        ensure
        @queued -= 1
        end
      end

      # HF15: the serving backend owns the count. Best-effort: a supervisor
      # stand-in without count_request never breaks routing.
      def count_routed(backend)
        return if backend.nil?
        return unless @supervisor.respond_to?(:count_request)

        @supervisor.count_request(backend)
      rescue StandardError
        nil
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
        mounted = @supervisor.mounted
        return json(503, { error: 'engine unavailable' }) unless mounted

        _name, entry = mounted
        return json(503, { error: 'engine unavailable' }) unless entry[:port]

        upstream = path
        query = env['QUERY_STRING'].to_s
        upstream += "?#{query}" unless query.empty?
        @forwarder.forward(entry[:port], upstream, method: env['REQUEST_METHOD'],
                           stream: path == '/metrics/stream', host: @engine_host)
      end

      def read_body(input)
        input.respond_to?(:read) ? input.read.to_s : ''
      end
    end
  end
end
