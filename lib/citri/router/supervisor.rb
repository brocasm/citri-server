# frozen_string_literal: true

require 'json'
require 'socket'
require_relative 'catalog'
require_relative 'ports'
require_relative '../dashboard/rack_support'

module Citri
  module Router
    # Engine child supervisor (Phase 5, P5-D13): spawn, readiness, kill, restart
    # policy, and the single engine table the router reads. Everything that
    # touches the OS (spawn/kill/reap/log/port/sleep/clock) is injected so the
    # state machine is testable with no real child. The supervisor is the sole
    # Process.wait2 caller: a reaper thread waits each child (P5-D13).
    class Supervisor
      include Citri::Dashboard::RackSupport::HostGuard

      # Restart policy (P5-D13): max 3 attempts, backoff 2 s / 5 s / 10 s.
      MAX_ATTEMPTS = 3
      BACKOFF = [2, 5, 10].freeze
      LOG_TAIL_BYTES = 2048
      FORBIDDEN_RESTART_RE = /model not found|draft not found/i
      # A dying engine can hold its GPU memory for tens of seconds past TERM
      # (WEBrick graceful shutdown unloading ~18 GB of weights). The next
      # engine's boot-time memory planner must not see that memory, so a
      # stop waits for the real exit and escalates to KILL after TERM_GRACE.
      TERM_GRACE = 15
      TERM_DEADLINE = 90
      JOURNAL_MAX = 20
      LOST_MAX = 20
      BUSY_STATES = %w[starting waiting_ready ready restarting stopping].freeze
      RUNNING_STATES = %w[starting waiting_ready ready restarting].freeze

      attr_writer :prober, :sleep, :reserve, :spawn

      def initialize(catalog:, spawn:, kill:, reap:, log_io:, sleep:, clock:,
                     prober: nil, reserve: nil, watch: true,
                     vram_probe: nil, vram_wait: 120, vram_max: nil)
        @catalog = catalog
        @spawn = spawn
        @kill = kill
        @reap = reap
        @log_io = log_io
        @sleep = sleep
        @clock = clock
        @prober = prober || lambda { |port|
          begin
            sock = Socket.tcp('127.0.0.1', port, connect_timeout: 0.5)
            sock.close
            true
          rescue StandardError
            false
          end
        }
        @reserve = reserve || -> { Ports.reserve }
        @watch = watch
        @vram_probe = vram_probe
        @vram_wait = vram_wait
        @vram_max = vram_max
        @engines = {}
        @mutex = Mutex.new
        @reaper_threads = {}
        @shutdown_done = false
      end

      # Start `backend` (blocking readiness). Returns {ok:, code:, ...}.
      # Concurrent start while the engine is `starting` returns `busy`.
      def start(backend, deadline: 600)
        entry = @catalog[backend]
        return { ok: false, code: 'invalid_backend', error: "unknown backend #{backend.inspect}" } unless entry

        @mutex.synchronize do
          current = @engines[backend]
          if current && BUSY_STATES.include?(current[:state])
            return { ok: false, code: 'busy', error: 'engine busy' }
          end

          # HF15: requests counts requests routed to this backend; started_at
          # is stamped when the engine becomes ready (uptime anchor).
          prior = @engines[backend]
          @engines[backend] = { ru: entry[:ru], models: entry[:models], pid: nil, pids: [], port: nil,
                                 state: 'starting', attempts: 0, log: +'',
                                 requests: 0, started_at: nil, phase_since: nil, journal: [],
                                 in_flight: 0, live: nil,
                                 lost: prior ? Array(prior[:lost]) : [],
                                 lost_total: prior ? prior[:lost_total].to_i : 0, loss_pid: nil }
          transition(@engines[backend], 'starting', step: 'starting')
        end

        # PO 2026-12-27: the VRAM gate runs here (busy checked, entry live)
        # so no spawn can begin while the previous engine still holds VRAM.
        vram = wait_vram_free(backend)
        return vram if vram

        spawn_with_retry(backend, deadline)
      end

      # Stop the engine: TERM to the child pid, then `stopped`.
      def stop(backend, reason: 'terminated')
        @mutex.synchronize do
          entry = @engines[backend]
          return { ok: false, code: 'invalid_backend', error: "unknown backend #{backend.inspect}" } unless entry
          return { ok: true, code: nil } if entry[:state] == 'stopped'

          reset_journal(entry)
          transition(entry, 'stopping', step: 'stopping')
        end
        terminate(backend, reason: reason)
        @mutex.synchronize { transition(@engines[backend], 'stopped', step: 'stopped') }
        { ok: true, code: nil }
      end

      # Stop every engine that is running, then start `backend`. VRAM release
      # is guaranteed by terminate (TERM/KILL, all tracked pids) plus the
      # VRAM gate in start before the new spawn (PO 2026-12-27).
      def switch(backend)
        running = @engines.select { |_name, entry| RUNNING_STATES.include?(entry[:state]) }
        running.each_key do |name|
          next if name == backend

          stop(name, reason: 'switch')
        end
        start(backend)
      end

      # Manual restart: refuses past MAX_ATTEMPTS and on abort-class log tails.
      def restart(backend, deadline: 600)
        entry = @engines[backend]
        return { ok: false, code: 'invalid_backend', error: "unknown backend #{backend.inspect}" } unless entry

        if entry[:attempts] >= MAX_ATTEMPTS
          return { ok: false, code: 'restart_limit', error: "restart attempts capped at #{MAX_ATTEMPTS}" }
        end
        tail = log_tail(backend)
        if tail.match?(FORBIDDEN_RESTART_RE)
          return { ok: false, code: 'restart_refused', error: 'abort-class exit: not restarted' }
        end

        @mutex.synchronize do
          reset_journal(entry)
          transition(entry, 'stopping', step: 'stopping')
        end
        terminate(backend, reason: 'restart')
        backoff = @mutex.synchronize do
          entry[:attempts] += 1
          transition(entry, 'restarting', step: 'restarting', detail: "attempt #{entry[:attempts]}")
          BACKOFF[entry[:attempts] - 1] || BACKOFF.last
        end
        @sleep.call(backoff) # PO-2: outside @mutex so status can read `restarting`
        @mutex.synchronize do
          return { ok: false, code: 'busy', error: 'restart superseded' } unless entry[:state] == 'restarting'

          transition(entry, 'starting', step: 'starting')
        end
        spawn_with_retry(backend, deadline)
      end

      # Snapshot for one backend (copy: mutating it never corrupts the table).
      def status(backend)
        entry = @engines[backend]
        return nil unless entry

        @mutex.synchronize { copy_entry(entry) }
      end

      # Full table copy: {backend => entry-dup}.
      def statuses
        @mutex.synchronize { @engines.transform_values { |entry| copy_entry(entry) } }
      end

      # In-flight brackets: a routed request increments, its completion
      # decrements (floored at zero). Best-effort, never raises on an
      # unknown backend.
      def begin_request(backend)
        @mutex.synchronize do
          entry = @engines[backend]
          entry[:in_flight] = entry[:in_flight].to_i + 1 if entry
        end
      end

      # `cut:` marks a forward that failed (5xx/exception) so a dead child
      # is recorded as a loss before the decrement, via record_loss. A
      # stopping engine is included: a forward cut to it (auto_switch
      # fallthrough) is a loss too, still deduped by the loss_pid guard.
      def end_request(backend, cut: false)
        @mutex.synchronize do
          entry = @engines[backend]
          next unless entry

          if cut && %w[ready stopping].include?(entry[:state]) && entry[:pid] && dead?(entry[:pid])
            record_loss(backend, entry, reason: entry[:state] == 'stopping' ? 'terminated' : 'engine_exited')
          end
          entry[:in_flight] = [entry[:in_flight].to_i - 1, 0].max
        end
      end

      # Last observed live identity for this instance (id/prompt_tokens),
      # frozen into the next loss event. Unknown backend is a no-op.
      def note_live(backend, id: nil, prompt_tokens: nil)
        @mutex.synchronize do
          entry = @engines[backend]
          entry[:live] = { id: id && id.to_s[0, 256], prompt_tokens: (prompt_tokens.is_a?(Numeric) ? prompt_tokens : nil) } if entry
        end
      end

      # HF15: count one completion request routed to `backend` (router calls
      # this at forward time — honest "requests routed to this backend").
      # Never raises on an unknown backend: the counter is best-effort.
      def count_request(backend)
        @mutex.synchronize do
          entry = @engines[backend]
          entry[:requests] = (entry[:requests] || 0) + 1 if entry
        end
      end

      # Backend currently mounted (ready), for /v1/* fallback routing.
      def mounted
        @engines.find { |_name, entry| entry[:state] == 'ready' }
      end

      # Autostart (W3-T3): start each listed backend in order after the HTTP
      # listener is up. Unknown names warn and are skipped; a failed start
      # warns too — never a boot failure. Sequential by design: order is kept.
      # `names` is a list of backend names; `logger` must answer `warn`.
      def autoup!(names, logger: Kernel)
        names.each do |name|
          unless @catalog[name]
            logger.warn("citri-server: autoup: unknown backend #{name.inspect} - skipped")
            next
          end

          result = start(name)
          next if result[:ok]

          logger.warn("citri-server: autoup: #{name} failed (#{result[:code]}): #{result[:error]}")
        end
      end

      # TERM every live child, then wait. Idempotent, safe from at_exit.
      def shutdown!
        return if @shutdown_done

        @shutdown_done = true
        pids = @engines.values.filter_map { |entry| entry[:pid] if entry[:pid] }
        pids.each do |pid|
          begin
            @kill.call(pid, 'TERM')
          rescue StandardError
            nil
          end
        end
        @reaper_threads.each_value do |thread|
          thread&.join(2)
        rescue StandardError
          nil
        end
      end

      private

      # One clock tick shared by phase_since and the journal entry. Caller
      # holds @mutex. Returns ts.
      def transition(entry, state, step: nil, detail: nil)
        ts = @clock.call
        entry[:state] = state
        entry[:phase_since] = ts
        append_journal(entry, ts, step, detail) if step
        ts
      end

      def append_journal(entry, ts, step, detail)
        item = { ts: ts, step: step }
        item[:detail] = detail if detail
        entry[:journal] = (Array(entry[:journal]) + [item]).last(JOURNAL_MAX)
      end

      # Journal-only note; no state change. Caller holds @mutex.
      def note(entry, step, detail: nil)
        append_journal(entry, @clock.call, step, detail)
      end

      def reset_journal(entry)
        entry[:journal] = []
      end

      # Reserve a port (3 attempts, P5-D4), spawn the child, then wait for
      # readiness. On EADDRINUSE-class death: retry with a fresh port; after
      # MAX_ATTEMPTS reserve failures: `port_exhausted`.
      def spawn_with_retry(backend, deadline)
        entry = @engines[backend]
        attempts = 0
        begin
          attempts += 1
          port = @reserve.call
          pid = spawn_child(backend, port)
          @mutex.synchronize do
            entry[:port] = port
            note(entry, 'spawning')
          end
          start_reaper(backend, pid) if @watch
          @mutex.synchronize { transition(entry, 'waiting_ready', step: 'waiting_ready') }

          result = wait_ready(backend, port, deadline)
          result[:port] = port
          if result[:ok]
            @mutex.synchronize do
              entry[:code] = nil
              entry[:started_at] = transition(entry, 'ready', step: 'ready') # HF15: uptime anchor
            end
            return result
          end

          # Not ready: the child is dead (engine_exited) or alive (timeout).
          pid = entry[:pid]
          @mutex.synchronize { transition(entry, 'stopping') } # no journal step
          terminate(backend, reason: 'terminated')
          @mutex.synchronize do
            entry[:code] = result[:code]
            entry[:log_tail] = result[:log_tail] if result[:log_tail]
            entry[:pid] = nil
            transition(entry, 'failed', step: 'failed', detail: result[:code].to_s)
          end
          result[:pid] = pid
          result[:log_tail] ||= log_tail(backend)
          return result
        rescue Errno::EADDRINUSE
          kill_spawned(backend)
          if attempts >= MAX_ATTEMPTS
            @mutex.synchronize do
              entry[:code] = 'port_exhausted'
              entry[:pid] = nil
              transition(entry, 'failed', step: 'failed', detail: 'port_exhausted')
            end
            return { ok: false, code: 'port_exhausted', error: 'port reservation exhausted' }
          end

          retry
        rescue StandardError => e
          @mutex.synchronize do
            entry[:code] = 'spawn_failed'
            entry[:pid] = nil
            transition(entry, 'failed', step: 'failed', detail: 'spawn_failed')
          end
          return { ok: false, code: 'spawn_failed', error: e.message }
        end
      end

      def spawn_child(backend, port)
        argv = engine_argv(backend, port)
        io = @log_io.call(backend)
        pid = @spawn.call(argv, io)
        @mutex.synchronize do
          entry = @engines[backend]
          if entry
            entry[:pid] = pid
            entry[:pids] = Array(entry[:pids]) + [pid]
          end
        end
        pid
      end

      # P5-D5: fixed argv, rackup -s webrick, 127.0.0.1, reserved port.
      def engine_argv(backend, port)
        entry = @catalog[backend]
        ['rackup', '-s', 'webrick', '-o', '127.0.0.1', '-p', port.to_s, entry[:ru].to_s]
      end

      # Readiness loop: the child dying wins over the port; else TCP connect
      # every POLL_SECONDS up to `deadline` (default 600 s, P5-D13). The clock
      # is sampled once per poll (injected, deterministic).
      POLL_SECONDS = 0.5

      def wait_ready(backend, port, deadline)
        started = @clock.call
        loop do
          return { ok: false, code: 'engine_exited', log_tail: log_tail(backend) } if child_dead?(backend)
          return { ok: true, code: nil } if @prober.call(port)
          return { ok: false, code: 'timeout', error: "readiness timed out after #{deadline} s" } if @clock.call - started >= deadline

          @sleep.call(POLL_SECONDS)
        end
      end

      def child_dead?(backend)
        entry = @engines[backend]
        return false unless entry

        pids = Array(entry[:pids])
        pids = [entry[:pid]].compact if pids.empty?
        return false if pids.empty?

        pids.all? { |pid| @reap.call(pid) == true }
      end

      # The sole wait2 caller (P5-D13): one thread per child. On death it marks
      # the engine `failed` with `engine_exited` and applies the restart policy.
      # `@reap` is a non-blocking probe (live child -> false), so poll: the
      # reaper must never mark a live, still-loading engine as exited.
      def start_reaper(backend, pid)
        @reaper_threads[backend] = Thread.new do
          begin
            until @reap.call(pid) == true
              @sleep.call(POLL_SECONDS)
            end
            failed = @mutex.synchronize do
              entry = @engines[backend]
              if entry && entry[:pid] == pid && RUNNING_STATES.include?(entry[:state])
                record_loss(backend, entry, reason: 'engine_exited')
                entry[:code] = 'engine_exited'
                entry[:log_tail] = log_tail(backend)
                transition(entry, 'failed', step: 'failed', detail: 'engine_exited')
                true
              else
                false
              end
            end
            maybe_restart(backend) if failed
          rescue StandardError
            nil
          end
        end
      end

      # Automatic restart (D-3): capped at MAX_ATTEMPTS, never for abort-class
      # log tails (P5-D13).
      def maybe_restart(backend)
        entry = @engines[backend]
        return unless entry
        return if entry[:attempts] >= MAX_ATTEMPTS
        return if log_tail(backend).match?(FORBIDDEN_RESTART_RE)

        vram = wait_vram_free(backend)
        return vram if vram

        backoff = @mutex.synchronize do
          entry[:attempts] += 1
          transition(entry, 'restarting', step: 'restarting', detail: "auto attempt #{entry[:attempts]}")
          BACKOFF[entry[:attempts] - 1] || BACKOFF.last
        end
        @sleep.call(backoff)
        @mutex.synchronize do
          entry = @engines[backend]
          return unless entry && entry[:state] == 'restarting'

          transition(entry, 'starting', step: 'starting')
        end
        spawn_with_retry(backend, 600)
      end

      def reap_thread(backend)
        @reaper_threads[backend]
      end

      def kill_child(backend)
        entry = @engines[backend]
        pid = entry && entry[:pid]
        return unless pid

        begin
          @kill.call(pid, 'TERM')
        rescue StandardError
          nil
        end
      end

      # TERM the child, wait for the real exit, escalate to KILL after
      # TERM_GRACE, give up (state still advances) at TERM_DEADLINE. VRAM is
      # released at child death; `switch`/`restart` must not spawn the next
      # engine before that (muse 0.3.2 aborts boot when free VRAM is short).
      def terminate(backend, reason: 'terminated')
        entry = @engines[backend]
        pids = entry ? live_pids(entry) : []
        return if pids.empty? && !(entry && entry[:pid])

        @mutex.synchronize do
          record_loss(backend, entry, reason: reason) if entry
          note(entry, 'terminating')
        end
        pids.each { |pid| @kill.call(pid, 'TERM') rescue nil }
        started = @clock.call
        killed = {}
        loop do
          remaining = live_pids(entry)
          break if remaining.empty?

          elapsed = @clock.call - started
          break if elapsed >= TERM_DEADLINE

          if elapsed >= TERM_GRACE
            remaining.each do |pid|
              next if killed[pid]

              begin
                @kill.call(pid, 'KILL')
              rescue StandardError
                nil
              end
              killed[pid] = true
            end
          end
          @sleep.call(POLL_SECONDS)
        end
        reap_thread(backend)&.join(2)
        @mutex.synchronize { note(entry, 'exited') }
        # Keep unreaped zombies in pids: the next start's VRAM gate can
        # re-send KILL to a child that ignored TERM and KILL so far.
        @mutex.synchronize { entry[:pids] = live_pids(entry) }
      end

      # Kill a child spawned during a failed reserve attempt (best-effort).
      def kill_spawned(backend)
        entry = @engines[backend]
        pid = entry && entry[:pid]
        return unless pid

        begin
          @kill.call(pid, 'TERM')
        rescue StandardError
          nil
        end
        @mutex.synchronize do
          if entry
            entry[:pids] = Array(entry[:pids]).reject { |p| p == pid }
            entry[:pid] = entry[:pids].last
          end
        end
      end

      # pids tracked for `entry` that the reap probe still reports alive.
      # No mutex: called with @mutex held, or from terminate's poll loop on
      # the same entry.
      def live_pids(entry)
        Array(entry[:pids]).select { |pid| @reap.call(pid) != true }
      end

      # Deep-ish copy of an entry for status/statuses: dup the entry, the
      # `lost` array and each of its events, and the `live` hash, so callers
      # can never mutate the table. Caller holds @mutex.
      def copy_entry(entry)
        copy = entry.dup
        copy[:lost] = Array(entry[:lost]).map(&:dup)
        copy[:live] = entry[:live].dup if entry[:live]
        copy
      end

      # Record one lost-request event for `entry`. Caller holds @mutex.
      # Guarded by pid: no pid, nothing in flight, or already marked for
      # this instance (`loss_pid`) records nothing.
      def record_loss(backend, entry, reason:)
        pid = entry[:pid]
        return if pid.nil? || entry[:in_flight].to_i <= 0 || entry[:loss_pid] == pid

        event = { at: @clock.call, backend: backend.to_s, pid: pid, port: entry[:port],
                  started_at: entry[:started_at], in_flight: entry[:in_flight].to_i,
                  reason: reason.to_s, id: entry.dig(:live, :id),
                  prompt_tokens: entry.dig(:live, :prompt_tokens) }
        entry[:lost] = (Array(entry[:lost]) + [event]).last(LOST_MAX)
        entry[:lost_total] = entry[:lost_total].to_i + 1
        entry[:loss_pid] = pid
        entry[:live] = nil
      end

      # Non-blocking dead probe: `@reap` raising (e.g. ESRCH) means not dead.
      def dead?(pid)
        @reap.call(pid) == true
      rescue StandardError
        false
      end

      # VRAM gate: before any spawn, wait until the probe reports used VRAM
      # at or below @vram_max. No probe or no max configured -> no gating
      # (feature off). Waits up to @vram_wait seconds, then re-sends KILL to
      # still-alive tracked pids and fails `vram_busy` — never spawn into a
      # full GPU (muse/qwen4 abort boot when free VRAM is short).
      # Returns nil when clear to spawn; a result hash (vram_busy) otherwise.
      def wait_vram_free(backend)
        return nil unless @vram_probe && @vram_max

        entry = @engines[backend]
        started = nil
        noted = false
        loop do
          used = begin
            @vram_probe.call
          rescue StandardError
            nil
          end
          return nil if used.nil?
          return nil if used && used <= @vram_max

          @mutex.synchronize do
            if entry && !noted
              note(entry, 'vram_wait', detail: "used #{vram_mb(used)} MB")
              noted = true
            end
          end

          started ||= @clock.call
          if @clock.call - started >= @vram_wait
            # The stubborn child usually belongs to the PREVIOUS backend's
            # entry (the switch case), so KILL every unreaped tracked pid.
            all_pids = @mutex.synchronize do
              @engines.values.flat_map { |e| Array(e[:pids]) }.uniq
            end
            all_pids.each do |pid|
              next if @reap.call(pid) == true

              begin
                @kill.call(pid, 'KILL')
              rescue StandardError
                nil
              end
            end
            @mutex.synchronize do
              if entry
                entry[:code] = 'vram_busy'
                entry[:pids] = live_pids(entry)
                transition(entry, 'failed', step: 'failed', detail: 'vram_busy')
              end
            end
            return { ok: false, code: 'vram_busy',
                     error: "GPU memory still in use after #{@vram_wait}s " \
                            "(#{vram_mb(used)} MB > #{vram_mb(@vram_max)} MB)" }
          end
          @sleep.call(POLL_SECONDS)
        end
      end

      def vram_mb(bytes)
        (bytes / (1024 * 1024)).to_i
      end

      # Last LOG_TAIL_BYTES of the backend log, for engine_exited reports.
      # The log io may be append-only (StringIO): seek back to the tail first.
      def log_tail(backend)
        io = @log_io.call(backend)
        return '' unless io.respond_to?(:read)

        begin
          size = io.size if io.respond_to?(:size)
          io.seek([size - LOG_TAIL_BYTES, 0].max) if size
          io.read.to_s
        rescue StandardError
          ''
        end
      end
    end
  end
end
