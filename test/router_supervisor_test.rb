# frozen_string_literal: true

require 'test_helper'
require 'citri/router'

# W2-T1: Supervisor state machine with injected spawner/prober. No real child.
class RouterSupervisorTest < Minitest::Test
  CATALOG = {
    'qwen4' => { ru: '/tmp/config_qwen4.ru', models: ['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b'] },
    'muse' => { ru: '/tmp/config_muse.ru', models: ['Muse 7B', 'muse-7b'] }
  }.freeze

  # Deterministic monotonic clock: every call advances by `step` seconds.
  class Clock
    def initialize(step: 1.0, now: 0.0)
      @step = step
      @now = now
    end

    def call
      current = @now
      @now += @step
      current
    end
  end

  # Child stand-in: pid + recorded signals; `alive` flips to false on TERM.
  class FakeChild
    attr_reader :pid, :signals
    attr_accessor :alive, :ignore_term

    def initialize(pid, alive: true)
      @pid = pid
      @alive = alive
      @signals = []
      @ignore_term = false
    end

    def kill(sig)
      @signals << sig
      @alive = false if sig == 'KILL' || (sig == 'TERM' && !@ignore_term)
      true
    rescue Errno::ESRCH
      false
    end
  end

  def setup
    @clock = Clock.new
    @children = {}
    @next_pid = 1000
    @child_alive = true
    @spawns = []
    @log_io = StringIO.new(sync: false)
    # Each backend gets its own log io (like a per-backend log file): the
    # supervisor's tail reads never consume the test's copy.
    @logs = { 'qwen4' => StringIO.new(sync: false), 'muse' => StringIO.new(sync: false) }
    @supervisor = Citri::Router::Supervisor.new(
      catalog: CATALOG,
      spawn: ->(_argv, _io) {
        pid = (@next_pid += 1)
        @spawns << { argv: _argv }
        @children[pid] = FakeChild.new(pid, alive: @child_alive)
        pid
      },
      kill: ->(pid, sig) { @children[pid]&.kill(sig) },
      reap: ->(pid) { @children[pid]&.alive == false },
      log_io: ->(_backend) { @logs.fetch(_backend) },
      sleep: ->(_seconds) { nil },
      clock: @clock,
      watch: false
    )
    # Readiness default: prober succeeds on its 2nd poll (1 failed poll before).
    @prober_polls = 0
    @prober_ok = true
    @supervisor.prober = lambda { |_port|
      @prober_polls += 1
      @prober_ok && @prober_polls >= 2
    }
  end

  # Build a supervisor sharing this test's fakes, with a different `watch`
  # flag (reaper on/off). The default setup supervisor has `watch: false`.
  def make_supervisor(watch:, vram_probe: nil, vram_max: nil, vram_wait: 120)
    # `reap` is both a predicate (`child_dead?`) and a blocking wait2
    # (`start_reaper`). Block only for the reaper's own wait, so
    # `child_dead?`/`wait_ready` stay non-blocking in the reaper thread.
    blocking_reap = lambda do |pid|
      if caller(1..1).first&.include?('start_reaper')
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        until @children[pid].nil? || @children[pid].alive == false
          raise 'blocking reap timed out' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

          sleep 0.005
        end
        true
      else
        @children[pid]&.alive == false
      end
    end
    sup = Citri::Router::Supervisor.new(
      catalog: CATALOG,
      spawn: ->(_argv, _io) {
        pid = (@next_pid += 1)
        @spawns << { argv: _argv }
        @children[pid] = FakeChild.new(pid, alive: @child_alive)
        pid
      },
      kill: ->(pid, sig) { @children[pid]&.kill(sig) },
      reap: blocking_reap,
      log_io: ->(_backend) { @logs.fetch(_backend) },
      sleep: ->(_seconds) { nil },
      clock: @clock,
      watch: watch,
      vram_probe: vram_probe, vram_max: vram_max, vram_wait: vram_wait
    )
    @prober_polls = 0
    @prober_ok = true
    sup.prober = lambda { |_port|
      @prober_polls += 1
      @prober_ok && @prober_polls >= 2
    }
    sup
  end

  def teardown
    @supervisor.shutdown!
  end

  def wait_starting(backend)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    loop do
      state = @supervisor.status(backend)&.dig(:state)
      return if %w[starting waiting_ready].include?(state)

      raise 'never reached starting state' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.01
    end
  end

  def wait_for(supervisor, backend, desc, timeout: 3)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      st = supervisor.status(backend)
      return st if yield(st)

      raise "timed out waiting for #{desc}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.01
    end
  end

  def journal_steps(status)
    Array(status[:journal]).map { |e| e[:step] }
  end

  # Sleep that blocks only on the first POLL_SECONDS poll (used by terminate),
  # then returns immediately. Returns a gate queue to release the block.
  def block_first_poll_sleep
    gate = Queue.new
    blocked = false
    @supervisor.sleep = lambda do |seconds|
      if seconds == Citri::Router::Supervisor::POLL_SECONDS && !blocked
        blocked = true
        gate.pop
      end
    end
    gate
  end

  # Sleep that blocks on integer backoff sleeps while `gate` is armed, poll
  # sleeps pass through. Returns the gate queue.
  def block_backoff_sleep
    gate = Queue.new
    @supervisor.sleep = lambda do |seconds|
      gate.pop if seconds.is_a?(Integer)
    end
    gate
  end

  def test_start_becomes_ready_when_prober_succeeds
    res = @supervisor.start('qwen4')
    assert_equal true, res[:ok]
    assert_equal 'ready', @supervisor.status('qwen4')[:state]
    assert_equal 2, @prober_polls # one failed poll, then success
  end

  def test_start_with_immediate_death_is_engine_exited_with_log_tail
    @child_alive = false # child dead at the first readiness check (death wins)
    @logs['qwen4'].write("abort: model not found: /tmp/missing.gguf\n")
    res = @supervisor.start('qwen4')
    assert_equal false, res[:ok]
    st = @supervisor.status('qwen4')
    assert_equal 'failed', st[:state]
    assert_equal 'engine_exited', st[:code]
    assert_includes st[:log_tail], 'model not found'
  end

  def test_live_child_that_never_accepts_times_out_child_killed_port_not_reused
    @prober_ok = false
    reserved = [4001, 4002]
    @supervisor.reserve = -> { reserved.shift }
    # Hold 4001 for the whole test: the timed-out port must not be reused.
    held = TCPServer.new('127.0.0.1', reserved.first)
    res = @supervisor.start('qwen4', deadline: 1)
    assert_equal false, res[:ok]
    assert_equal 'timeout', res[:code]
    assert_equal 4001, res[:port]
    st = @supervisor.status('qwen4')
    assert_equal 'failed', st[:state]
    assert_equal 'timeout', st[:code]
    assert_includes @children[res[:pid]].signals, 'TERM' # child killed on timeout
    # Next start reserves a different port: the timed-out one is not reused.
    @supervisor.start('qwen4', deadline: 1)
    assert_equal 4002, @supervisor.status('qwen4')[:port]
  ensure
    held&.close
  end

  def test_status_returns_a_copy
    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    st[:state] = 'corrupted'
    assert_equal 'ready', @supervisor.status('qwen4')[:state]
  end

  # HF15: the ready transition stamps started_at (clock injected); uptime is
  # derived by consumers, the supervisor only records the timestamp.
  def test_ready_transition_stamps_started_at
    @supervisor.start('qwen4')
    started_at = @supervisor.status('qwen4')[:started_at]
    assert_kind_of Numeric, started_at, 'ready engines carry started_at (uptime anchor)'
  end

  def test_count_request_increments_per_backend_and_survives_restart
    @supervisor.start('qwen4')
    @supervisor.count_request('qwen4')
    @supervisor.count_request('qwen4')
    assert_equal 2, @supervisor.status('qwen4')[:requests]
    @supervisor.start('muse')
    @supervisor.count_request('muse')
    assert_equal 1, @supervisor.status('muse')[:requests]
    assert_equal 2, @supervisor.status('qwen4')[:requests]
  end

  def test_stop_sends_term_to_child_pid_and_marks_stopped
    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    res = @supervisor.stop('qwen4')
    assert_equal true, res[:ok]
    assert_includes @children[st[:pid]].signals, 'TERM'
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  # A dying engine can hold its GPU memory for tens of seconds past TERM;
  # stop must not report done (switch would boot the next engine into a
  # full GPU) before the child is really gone. TERM -> wait -> KILL.
  def test_stop_escalates_to_kill_when_child_ignores_term
    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    @children[st[:pid]].ignore_term = true
    res = @supervisor.stop('qwen4')
    assert_equal true, res[:ok]
    child = @children[st[:pid]]
    assert_equal %w[TERM KILL], child.signals
    assert_equal false, child.alive
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  def test_switch_stops_active_before_starting_target
    @supervisor.start('qwen4')
    q = @supervisor.status('qwen4')
    res = @supervisor.switch('muse')
    assert_equal true, res[:ok]
    assert_includes @children[q[:pid]].signals, 'TERM'
    assert_equal 'ready', @supervisor.status('muse')[:state]
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  # The muse 0.3.2 boot aborts when the sibling's VRAM is still held; the
  # switch must not start the target until the lingering child is dead.
  def test_switch_escalates_kill_on_lingering_engine_before_starting_target
    @supervisor.start('qwen4')
    q = @supervisor.status('qwen4')
    @children[q[:pid]].ignore_term = true
    res = @supervisor.switch('muse')
    assert_equal true, res[:ok]
    assert_equal %w[TERM KILL], @children[q[:pid]].signals
    assert_equal false, @children[q[:pid]].alive
    assert_equal 'ready', @supervisor.status('muse')[:state]
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  def test_concurrent_start_while_starting_is_busy
    gate = Queue.new
    @supervisor.prober = ->(_port) { gate.pop; true }
    thread = Thread.new { @supervisor.start('qwen4') }
    wait_starting('qwen4')
    res = @supervisor.start('qwen4')
    assert_equal false, res[:ok]
    assert_equal 'busy', res[:code]
    gate.push(true)
    thread.join
    assert_equal 'ready', @supervisor.status('qwen4')[:state]
  end

  def test_three_spawn_eaddrinuse_failures_give_port_exhausted
    reserved = [4001, 4002, 4003]
    @supervisor.reserve = -> { reserved.shift }
    # The child dies at its own bind (EADDRINUSE): the spawn raises.
    @supervisor.spawn = lambda do |_argv, _io|
      raise Errno::EADDRINUSE
    end
    res = @supervisor.start('qwen4', deadline: 1)
    assert_equal false, res[:ok]
    assert_equal 'port_exhausted', res[:code]
    assert_empty reserved # three reserve calls consumed (4001..4003)
  end

  def test_restart_caps_at_three_attempts_with_backoff
    @prober_ok = false
    backoffs = []
    # Fake sleep: records the backoff schedule without waiting (P5-D13: 2/5/10 s).
    @supervisor.sleep = ->(seconds) { backoffs << seconds }
    res = @supervisor.start('qwen4', deadline: 1)
    assert_equal false, res[:ok]
    assert_equal 'timeout', res[:code]
    # Attempts 2 and 3 run (backoff 2 s then 5 s), then the cap refuses.
    r1 = @supervisor.restart('qwen4', deadline: 1)
    assert_equal false, r1[:ok]
    assert_equal 'timeout', r1[:code]
    r2 = @supervisor.restart('qwen4', deadline: 1)
    assert_equal false, r2[:ok]
    assert_equal 'timeout', r2[:code]
    r3 = @supervisor.restart('qwen4')
    assert_equal false, r3[:ok]
    assert_equal 'timeout', r3[:code] # attempt 3 still runs (attempts == 3)
    r4 = @supervisor.restart('qwen4')
    assert_equal false, r4[:ok]
    assert_equal 'restart_limit', r4[:code] # cap reached: refused
    assert_equal [2, 5, 10], backoffs.select { |s| s.is_a?(Integer) } # P5-D13 schedule (poll sleeps are 0.5)
    assert_equal 3, @supervisor.status('qwen4')[:attempts]
  end

  def test_restart_refused_when_log_tail_matches_model_not_found
    @prober_ok = false
    @supervisor.start('qwen4', deadline: 1) # timeout failure
    @logs['qwen4'].write("abort: model not found: /tmp/x.gguf\n")
    res = @supervisor.restart('qwen4')
    assert_equal false, res[:ok]
    assert_equal 'restart_refused', res[:code]
    assert_equal 1, @spawns.size # no new spawn happened
  end

  def test_shutdown_terminates_every_live_child
    @supervisor.start('qwen4')
    @supervisor.start('muse')
    @supervisor.shutdown!
    @children.each_value do |child|
      assert_includes child.signals, 'TERM'
    end
  end

  def test_unknown_backend_returns_invalid_backend
    res = @supervisor.start('nope')
    assert_equal false, res[:ok]
    assert_equal 'invalid_backend', res[:code]
  end
  # W3-T3: autoup! starts the listed backends in order; an unknown name warns
  # and is skipped (never a boot failure).
  def test_autoup_starts_listed_backends_in_order_and_skips_unknown
    # Logger stand-in: the daemon's stderr is a StringIO (no public #warn),
    # so autoup! goes through Kernel.warn by default and takes `logger:` here.
    warnings = []
    logger = Object.new
    logger.define_singleton_method(:warn) { |msg| warnings << msg }
    @supervisor.autoup!(['bogus', 'qwen4', 'muse'], logger: logger)
    assert_equal ['/tmp/config_qwen4.ru', '/tmp/config_muse.ru'],
                 @spawns.map { |s| s[:argv].find { |a| a.start_with?('/tmp/config_') } }
    assert_equal 'ready', @supervisor.status('qwen4')[:state]
    assert_equal 'ready', @supervisor.status('muse')[:state]
    assert_equal 1, warnings.size
    assert_match(/bogus/, warnings.first)
  end

  # 08-01: start writes starting -> waiting_ready before wait_ready blocks,
  # journals each step, and only stamps started_at at ready.
  def test_start_writes_waiting_ready_and_journals_steps_before_ready
    gate = Queue.new
    @supervisor.prober = ->(_port) { gate.pop; true }
    thread = Thread.new { @supervisor.start('qwen4') }
    st = wait_for(@supervisor, 'qwen4', 'waiting_ready') { |s| s && s[:state] == 'waiting_ready' }
    assert_equal %w[starting spawning waiting_ready], journal_steps(st)
    assert_nil st[:started_at]
    assert_kind_of Numeric, st[:phase_since]
    assert_kind_of Array, st[:journal]
    gate.push(true)
    thread.join
    st = @supervisor.status('qwen4')
    assert_equal 'ready', st[:state]
    assert_equal 'ready', journal_steps(st).last
    assert_equal st[:phase_since], st[:started_at]
  end

  def test_stop_writes_stopping_and_journals_before_terminate_waits
    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    @children[st[:pid]].ignore_term = true
    gate = block_first_poll_sleep
    thread = Thread.new { @supervisor.stop('qwen4') }
    st = wait_for(@supervisor, 'qwen4', 'stopping') { |s| s && s[:state] == 'stopping' }
    assert_equal %w[stopping terminating], journal_steps(st)
    gate.push(true)
    thread.join
    st = @supervisor.status('qwen4')
    assert_equal 'stopped', st[:state]
    assert_equal %w[stopping terminating exited stopped], journal_steps(st)
  end

  def test_start_while_stopping_is_busy
    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    @children[st[:pid]].ignore_term = true
    gate = block_first_poll_sleep
    thread = Thread.new { @supervisor.stop('qwen4') }
    wait_for(@supervisor, 'qwen4', 'stopping') { |s| s && s[:state] == 'stopping' }
    res = @supervisor.start('qwen4')
    assert_equal false, res[:ok]
    assert_equal 'busy', res[:code]
    gate.push(true)
    thread.join
  end

  def test_restart_writes_restarting_and_releases_mutex_during_backoff
    @supervisor.start('qwen4')
    gate = block_backoff_sleep
    thread = Thread.new { @supervisor.restart('qwen4', deadline: 1) }
    st = wait_for(@supervisor, 'qwen4', 'restarting') { |s| s && s[:state] == 'restarting' }
    # status() returned while the backoff sleep is blocked: mutex released.
    assert_equal %w[stopping terminating exited restarting], journal_steps(st)
    assert_equal 'attempt 1', st[:journal].last[:detail]
    gate.push(true)
    thread.join
    st = @supervisor.status('qwen4')
    assert_equal 'ready', st[:state]
    assert_equal 1, st[:attempts]
    assert_equal %w[starting spawning waiting_ready ready], journal_steps(st).last(4)
  end

  def test_restart_refusals_leave_state_journal_and_phase_since_unchanged
    @prober_ok = false
    @supervisor.start('qwen4', deadline: 1) # timeout failure
    entry = @supervisor.instance_variable_get(:@engines)['qwen4']
    entry[:attempts] = Citri::Router::Supervisor::MAX_ATTEMPTS
    before = @supervisor.status('qwen4')
    spawns_before = @spawns.size
    res = @supervisor.restart('qwen4')
    assert_equal 'restart_limit', res[:code]
    after = @supervisor.status('qwen4')
    assert_equal before[:state], after[:state]
    assert(before[:journal] == after[:journal], 'journal changed on refusal')
    assert(before[:phase_since] == after[:phase_since], 'phase_since changed on refusal')
    assert_equal spawns_before, @spawns.size

    entry[:attempts] = 0
    @logs['qwen4'].write("abort: model not found: /tmp/x.gguf\n")
    before = @supervisor.status('qwen4')
    res = @supervisor.restart('qwen4')
    assert_equal 'restart_refused', res[:code]
    after = @supervisor.status('qwen4')
    assert_equal before[:state], after[:state]
    assert(before[:journal] == after[:journal], 'journal changed on refusal')
    assert(before[:phase_since] == after[:phase_since], 'phase_since changed on refusal')
    assert_equal spawns_before, @spawns.size
  end

  def test_restart_superseded_by_stop_during_backoff_returns_busy_without_spawn
    @supervisor.start('qwen4')
    gate = block_backoff_sleep
    thread = Thread.new { @supervisor.restart('qwen4', deadline: 1) }
    wait_for(@supervisor, 'qwen4', 'restarting') { |s| s && s[:state] == 'restarting' }
    assert_equal true, @supervisor.stop('qwen4')[:ok]
    spawns_after_stop = @spawns.size
    gate.push(true)
    res = thread.value
    assert_equal false, res[:ok]
    assert_equal 'busy', res[:code]
    assert_equal spawns_after_stop, @spawns.size
    assert_equal 'stopped', @supervisor.status('qwen4')[:state]
  end

  def test_phase_since_changes_on_each_transition_and_started_at_only_at_ready
    @supervisor.start('qwen4')
    first = @supervisor.status('qwen4')
    assert_kind_of Numeric, first[:phase_since]
    assert_equal first[:phase_since], first[:started_at]
    @supervisor.stop('qwen4')
    stopped = @supervisor.status('qwen4')
    assert_kind_of Numeric, stopped[:phase_since]
    assert_operator stopped[:phase_since], :>, first[:phase_since]
  end

  def test_stop_on_already_stopped_leaves_state_journal_and_phase_since_unchanged
    @supervisor.start('qwen4')
    @supervisor.stop('qwen4')
    before = @supervisor.status('qwen4')
    res = @supervisor.stop('qwen4')
    assert_equal true, res[:ok]
    after = @supervisor.status('qwen4')
    assert_equal before[:state], after[:state]
    assert(before[:journal] == after[:journal], 'journal changed on refusal')
    assert(before[:phase_since] == after[:phase_since], 'phase_since changed on refusal')
  end

  def test_journal_capped_at_twenty_with_oldest_dropped
    @supervisor.start('qwen4')
    @supervisor.stop('qwen4')
    entry = @supervisor.instance_variable_get(:@engines)['qwen4']
    25.times { @supervisor.send(:note, entry, 'stopped') }
    assert_equal 20, entry[:journal].size
    assert_equal ['stopped'] * 20, entry[:journal].map { |e| e[:step] }
    entry[:journal].each do |item|
      assert_includes item.keys, :ts
      assert_includes item.keys, :step
      assert_kind_of Numeric, item[:ts]
    end
  end

  def test_reaper_death_marks_failed_then_maybe_restart_journals_continued
    sup = make_supervisor(watch: true)
    sup.start('qwen4')
    pid = sup.status('qwen4')[:pid]
    gate = Queue.new
    sup.sleep = lambda do |seconds|
      gate.pop if seconds.is_a?(Integer)
    end
    @children[pid].kill('TERM') # child dies while ready
    st = wait_for(sup, 'qwen4', 'restarting') { |s| s && s[:state] == 'restarting' }
    steps = journal_steps(st)
    assert_includes steps, 'failed'
    failed = st[:journal].find { |e| e[:step] == 'failed' }
    assert_equal 'engine_exited', failed[:detail]
    # Journal continued (no reset): initial starting is still first.
    assert_equal 'starting', steps.first
    assert_equal 'auto attempt 1', st[:journal].last[:detail]
    gate.push(true)
    wait_for(sup, 'qwen4', 'ready after auto-restart') { |s| s && s[:state] == 'ready' }
    st = sup.status('qwen4')
    assert_equal 1, st[:attempts]
    assert_includes journal_steps(st), 'starting'
  ensure
    sup&.shutdown!
  end

  def test_reaper_ignores_death_while_stopping
    sup = make_supervisor(watch: true)
    sup.start('qwen4')
    # Child death lands during TERM; reaper must ignore it (state `stopping`).
    pid = sup.status('qwen4')[:pid]
    assert pid, 'child spawned'
    assert_equal true, sup.stop('qwen4')[:ok]
    # Give the reaper a chance to (incorrectly) run before asserting.
    sleep 0.1
    st = sup.status('qwen4')
    assert_equal 'stopped', st[:state]
    assert_equal 0, st[:attempts]
    refute_includes journal_steps(st), 'failed'
    assert_equal %w[stopping terminating exited stopped], journal_steps(st)
  ensure
    sup&.shutdown!
  end

  def test_maybe_restart_does_not_spawn_when_stop_flips_state_during_backoff
    sup = make_supervisor(watch: false)
    sup.start('qwen4')
    pid = sup.status('qwen4')[:pid]
    @children[pid].kill('TERM')
    release = Queue.new
    entered = Queue.new
    sup.sleep = lambda do |seconds|
      if seconds.is_a?(Integer)
        entered.push(:blocked)
        release.pop
      end
    end
    # Block stop inside its first @mutex.synchronize (reset_journal is called
    # under the lock), so the state is still `restarting` while maybe_restart
    # wakes from backoff and reaches its re-check.
    reset_entered = Queue.new
    reset_release = Queue.new
    sup.define_singleton_method(:reset_journal) do |entry|
      reset_entered.push(:blocked)
      reset_release.pop
      entry[:journal] = []
    end
    spawns_before = @spawns.size
    thread = Thread.new { sup.send(:maybe_restart, 'qwen4') }
    entered.pop # maybe_restart is blocked in the backoff sleep
    stop_thread = Thread.new { sup.stop('qwen4') }
    reset_entered.pop # stop holds @mutex inside reset_journal
    release.push(true)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    sleep 0.01 until thread.status == 'sleep' || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    assert_equal 'sleep', thread.status, 'maybe_restart must be blocked on @mutex before stop releases it'
    reset_release.push(true)
    thread.join(2)
    stop_thread.join(2)
    refute thread.alive?
    refute stop_thread.alive?
    assert_equal spawns_before, @spawns.size, 'no respawn after a stop during backoff'
    assert_equal 'stopped', sup.status('qwen4')[:state]
  ensure
    sup&.shutdown!
  end

  # PO 2026-12-27: the switch's VRAM gate polls until the dying engine releases
  # GPU memory, then spawns. Journal `vram_wait` once, not on every poll.
  def test_start_waits_for_vram_release_before_spawning
    used = 4 * 1024**3
    polls = 0
    probe = lambda do
      polls += 1
      used = 512 * 1024**2 if polls >= 4
      used
    end
    sup = make_supervisor(watch: false, vram_probe: probe, vram_max: 2 * 1024**3, vram_wait: 10)
    res = sup.start('qwen4')
    assert_equal true, res[:ok]
    assert_equal 1, @spawns.size
    assert_operator polls, :>=, 4
    st = sup.status('qwen4')
    steps = journal_steps(st)
    assert_equal 1, steps.count('vram_wait'), 'vram_wait journaled once on entering wait'
    assert_match(/used 4096 MB/, st[:journal].find { |e| e[:step] == 'vram_wait' }[:detail])
  ensure
    sup&.shutdown!
  end

  def test_start_fails_vram_busy_when_probe_stays_high
    sup = make_supervisor(watch: false, vram_probe: -> { 4 * 1024**3 },
                          vram_max: 2 * 1024**3, vram_wait: 2)
    res = sup.start('qwen4')
    assert_equal false, res[:ok]
    assert_equal 'vram_busy', res[:code]
    assert_match(/GPU memory still in use after 2s \(4096 MB > 2048 MB\)/, res[:error])
    assert_empty @spawns, 'no spawn into a full GPU'
    st = sup.status('qwen4')
    assert_equal 'failed', st[:state]
    assert_equal 'vram_busy', st[:code]
    assert_includes journal_steps(st), 'vram_wait'
    failed = st[:journal].find { |e| e[:step] == 'failed' }
    assert_equal 'vram_busy', failed[:detail]
  ensure
    sup&.shutdown!
  end

  def test_vram_gate_skipped_when_probe_returns_nil
    polls = 0
    probe = -> { polls += 1; nil }
    sup = make_supervisor(watch: false, vram_probe: probe, vram_max: 2 * 1024**3, vram_wait: 10)
    assert_equal true, sup.start('qwen4')[:ok]
    assert_equal 1, @spawns.size
    assert_equal 1, polls
    refute_includes journal_steps(sup.status('qwen4')), 'vram_wait'
  ensure
    sup&.shutdown!
  end

  # Leaked rackup orphans: terminate must TERM/KILL every tracked pid, not just
  # the last one, and clear the pid list when done.
  def test_terminate_tracks_and_kills_all_spawned_pids
    @supervisor.start('qwen4')
    pid1 = @supervisor.status('qwen4')[:pid]
    pid2 = @supervisor.send(:spawn_child, 'qwen4', 4321)
    entry = @supervisor.instance_variable_get(:@engines)['qwen4']
    assert_equal [pid1, pid2], entry[:pids]

    @children[pid1].ignore_term = true
    @supervisor.instance_variable_set(:@reap, lambda do |pid|
      pid == pid1 ? false : (@children[pid]&.alive == false)
    end)
    assert_equal true, @supervisor.stop('qwen4')[:ok]
    assert_equal %w[TERM KILL], @children[pid1].signals
    assert_equal %w[TERM], @children[pid2].signals
    assert_equal [pid1], entry[:pids], 'unreaped zombie stays tracked for the VRAM gate'
  end

  def test_maybe_restart_gates_on_vram_and_does_not_crash_loop
    sup = make_supervisor(watch: false, vram_probe: -> { 4 * 1024**3 },
                          vram_max: 2 * 1024**3, vram_wait: 1)
    sup.start('qwen4')
    spawns_before = @spawns.size
    res = sup.send(:maybe_restart, 'qwen4')
    assert_equal false, res[:ok]
    assert_equal 'vram_busy', res[:code]
    assert_equal spawns_before, @spawns.size, 'no respawn while GPU is full'
    st = sup.status('qwen4')
    assert_equal 'failed', st[:state]
    assert_equal 'vram_busy', st[:code]
  ensure
    sup&.shutdown!
  end

  def test_vram_gate_resends_kill_to_stubborn_tracked_pid
    used = nil
    sup = make_supervisor(watch: false, vram_probe: -> { used },
                          vram_max: 2 * 1024**3, vram_wait: 2)
    assert_equal true, sup.start('qwen4')[:ok]
    pid = sup.status('qwen4')[:pid]
    child = @children[pid]
    child.define_singleton_method(:kill) { |sig| @signals << sig; false } # never dies
    assert_equal true, sup.stop('qwen4')[:ok]
    assert_equal %w[TERM KILL], child.signals
    assert_equal [pid], sup.instance_variable_get(:@engines)['qwen4'][:pids]
    used = 4 * 1024**3
    res = sup.start('muse')
    assert_equal 'vram_busy', res[:code]
    assert_equal 2, child.signals.count('KILL'), 'gate re-sent KILL before failing'
  ensure
    sup&.shutdown!
  end

  # 10-01: in-flight tracking (Wave 1).
  def test_begin_end_request_track_in_flight_floored_at_zero_and_ignore_unknown_backend
    @supervisor.begin_request('nope')
    @supervisor.end_request('nope')
    @supervisor.end_request('nope', cut: true)
    @supervisor.note_live('nope', id: 'x', prompt_tokens: 1)

    @supervisor.start('qwen4')
    assert_equal 0, @supervisor.status('qwen4')[:in_flight]
    @supervisor.begin_request('qwen4')
    @supervisor.begin_request('qwen4')
    assert_equal 2, @supervisor.status('qwen4')[:in_flight]
    @supervisor.end_request('qwen4')
    assert_equal 1, @supervisor.status('qwen4')[:in_flight]
    @supervisor.end_request('qwen4')
    @supervisor.end_request('qwen4') # over-decrement floors at zero
    assert_equal 0, @supervisor.status('qwen4')[:in_flight]
  end

  def test_stop_with_in_flight_records_one_terminated_lost_event
    @supervisor.start('qwen4')
    before = @supervisor.status('qwen4')
    @supervisor.begin_request('qwen4')
    @supervisor.stop('qwen4')
    st = @supervisor.status('qwen4')
    assert_equal 1, st[:lost_total]
    assert_equal 1, st[:lost].size
    event = st[:lost].first
    assert_kind_of Numeric, event[:at]
    assert_equal 'qwen4', event[:backend]
    assert_equal before[:pid], event[:pid]
    assert_equal before[:port], event[:port]
    assert_equal before[:started_at], event[:started_at]
    assert_equal 1, event[:in_flight]
    assert_equal 'terminated', event[:reason]
    assert_nil event[:id]
    assert_nil event[:prompt_tokens]
    assert_equal before[:pid], st[:loss_pid]
  end

  def test_second_stop_or_terminate_does_not_double_count_loss
    @supervisor.start('qwen4')
    @supervisor.begin_request('qwen4')
    @supervisor.stop('qwen4')
    assert_equal 1, @supervisor.status('qwen4')[:lost_total]
    assert_equal true, @supervisor.stop('qwen4')[:ok]
    @supervisor.send(:terminate, 'qwen4', reason: 'terminated')
    assert_equal 1, @supervisor.status('qwen4')[:lost_total]
    assert_equal 1, @supervisor.status('qwen4')[:lost].size
  end

  def test_switch_and_restart_record_their_own_loss_reasons
    @supervisor.start('qwen4')
    @supervisor.begin_request('qwen4')
    @supervisor.switch('muse')
    st = @supervisor.status('qwen4')
    assert_equal 1, st[:lost_total]
    assert_equal 'switch', st[:lost].first[:reason]

    @supervisor.begin_request('muse')
    @supervisor.restart('muse')
    st = @supervisor.status('muse')
    assert_equal 1, st[:lost_total]
    assert_equal 'restart', st[:lost].first[:reason]
  end

  def test_reaper_records_loss_only_when_in_flight
    sup = make_supervisor(watch: true)
    begin
      sup.start('qwen4')
      pid = sup.status('qwen4')[:pid]
      sup.begin_request('qwen4')
      gate = Queue.new
      sup.sleep = lambda do |seconds|
        gate.pop if seconds.is_a?(Integer)
      end
      @children[pid].kill('TERM')
      st = wait_for(sup, 'qwen4', 'restarting after reaper death') { |s| s && s[:state] == 'restarting' }
      assert_equal 1, st[:lost_total]
      assert_equal 1, st[:lost].size
      assert_equal 'engine_exited', st[:lost].first[:reason]
      assert_equal pid, st[:lost].first[:pid]
      assert_equal 1, st[:lost].first[:in_flight]
      gate.push(true)
    ensure
      sup&.shutdown!
    end

    sup = make_supervisor(watch: true)
    begin
      sup.start('qwen4')
      pid = sup.status('qwen4')[:pid]
      gate = Queue.new
      sup.sleep = lambda do |seconds|
        gate.pop if seconds.is_a?(Integer)
      end
      @children[pid].kill('TERM')
      st = wait_for(sup, 'qwen4', 'restarting after idle reaper death') { |s| s && s[:state] == 'restarting' }
      assert_empty st[:lost]
      assert_equal 0, st[:lost_total]
      gate.push(true)
    ensure
      sup&.shutdown!
    end
  end

  def test_end_request_cut_records_loss_once_for_dead_child_and_not_for_live_child
    sup = make_supervisor(watch: true)
    begin
      sup.start('qwen4')
      pid = sup.status('qwen4')[:pid]
      sup.begin_request('qwen4')
      @children[pid].alive = false
      sup.end_request('qwen4', cut: true)
      # Whichever path wins (cut or reaper), exactly one event, frozen at 1.
      st = wait_for(sup, 'qwen4', 'single loss event') { |s| s && s[:lost_total].to_i >= 1 }
      assert_equal 1, st[:lost_total]
      assert_equal 1, st[:lost].size
      assert_equal 'engine_exited', st[:lost].first[:reason]
      assert_equal 1, st[:lost].first[:in_flight]
      sleep 0.2 # let a trailing reaper pass run: still no duplicate
      assert_equal 1, sup.status('qwen4')[:lost_total]
    ensure
      sup&.shutdown!
    end

    # Living child: a cut does not fabricate a loss.
    @supervisor.start('muse')
    @supervisor.begin_request('muse')
    @supervisor.end_request('muse', cut: true)
    st = @supervisor.status('muse')
    assert_equal 0, st[:in_flight]
    assert_empty st[:lost]
    assert_equal 0, st[:lost_total]
  end

  def test_end_request_cut_to_stopping_engine_records_one_terminated_loss
    @supervisor.start('qwen4')
    pid = @supervisor.status('qwen4')[:pid]
    @supervisor.begin_request('qwen4')
    # auto_switch fallthrough: the mounted engine is being stopped and its
    # dead child answers 503, so the router ends the request with cut: true.
    @supervisor.instance_variable_get(:@engines)['qwen4'][:state] = 'stopping'
    @children[pid].alive = false
    @supervisor.end_request('qwen4', cut: true)
    st = @supervisor.status('qwen4')
    assert_equal 1, st[:lost_total]
    assert_equal 1, st[:lost].size
    assert_equal 'terminated', st[:lost].first[:reason]
    assert_equal pid, st[:lost].first[:pid]
    assert_equal 1, st[:lost].first[:in_flight]

    # Double cut: the loss_pid guard prevents a second event.
    @supervisor.begin_request('qwen4')
    @supervisor.end_request('qwen4', cut: true)
    st = @supervisor.status('qwen4')
    assert_equal 1, st[:lost_total]
    assert_equal 1, st[:lost].size
  end

  def test_start_preserves_lost_and_lost_total_across_entry_rebuild
    @supervisor.start('qwen4')
    first_pid = @supervisor.status('qwen4')[:pid]
    @supervisor.begin_request('qwen4')
    @supervisor.stop('qwen4')
    assert_equal 1, @supervisor.status('qwen4')[:lost_total]

    @supervisor.start('qwen4')
    st = @supervisor.status('qwen4')
    assert_equal 1, st[:lost_total]
    assert_equal 1, st[:lost].size
    assert_equal first_pid, st[:lost].first[:pid]
    assert_equal 0, st[:in_flight]
    assert_nil st[:live]
    assert_nil st[:loss_pid]

    @supervisor.begin_request('qwen4')
    @supervisor.stop('qwen4')
    st = @supervisor.status('qwen4')
    assert_equal 2, st[:lost_total]
    assert_equal 2, st[:lost].size
    refute_equal first_pid, st[:lost].last[:pid]
  end

  def test_note_live_freezes_id_and_prompt_tokens_into_loss_event_and_clears
    @supervisor.start('qwen4')
    @supervisor.note_live('qwen4', id: 'chatcmpl-x', prompt_tokens: 73_000)
    assert_equal({ id: 'chatcmpl-x', prompt_tokens: 73_000 }, @supervisor.status('qwen4')[:live])
    @supervisor.begin_request('qwen4')
    @supervisor.stop('qwen4')
    st = @supervisor.status('qwen4')
    assert_equal 'chatcmpl-x', st[:lost].first[:id]
    assert_equal 73_000, st[:lost].first[:prompt_tokens]
    assert_nil st[:live], 'live is cleared after a loss'

    @supervisor.start('qwen4')
    @supervisor.begin_request('qwen4')
    @supervisor.stop('qwen4')
    event = @supervisor.status('qwen4')[:lost].last
    assert_nil event[:id]
    assert_nil event[:prompt_tokens]
  end

  # 10-SECURITY L-1: id from the relayed upstream snapshot is capped at 256.
  def test_note_live_truncates_overlong_id_to_256
    @supervisor.start('qwen4')
    @supervisor.note_live('qwen4', id: 'x' * 300, prompt_tokens: 42)
    assert_equal 'x' * 256, @supervisor.status('qwen4')[:live][:id]
    assert_equal 42, @supervisor.status('qwen4')[:live][:prompt_tokens]
  end

  # 10-SECURITY L-2: non-numeric prompt_tokens from upstream becomes nil.
  def test_note_live_non_numeric_prompt_tokens_becomes_nil
    @supervisor.start('qwen4')
    @supervisor.note_live('qwen4', id: 'chatcmpl-x', prompt_tokens: 'not-a-number')
    assert_equal 'chatcmpl-x', @supervisor.status('qwen4')[:live][:id]
    assert_nil @supervisor.status('qwen4')[:live][:prompt_tokens]
  end

  # 10-REVIEW M-1: unknown id stays nil (never ""), present id is kept, capped at 256.
  def test_note_live_absent_id_stays_nil_and_present_id_kept
    @supervisor.start('qwen4')
    @supervisor.note_live('qwen4', prompt_tokens: 42)
    assert_nil @supervisor.status('qwen4')[:live][:id]
    assert_equal 42, @supervisor.status('qwen4')[:live][:prompt_tokens]

    @supervisor.note_live('qwen4', id: 'x' * 300, prompt_tokens: 42)
    assert_equal 'x' * 256, @supervisor.status('qwen4')[:live][:id]
  end

  def test_lost_ring_keeps_last_twenty_events_while_total_keeps_counting
    pids = []
    21.times do
      @supervisor.start('qwen4')
      pids << @supervisor.status('qwen4')[:pid]
      @supervisor.begin_request('qwen4')
      @supervisor.stop('qwen4')
    end
    st = @supervisor.status('qwen4')
    assert_equal 21, st[:lost_total]
    assert_equal 20, st[:lost].size
    assert_equal pids.last(20), st[:lost].map { |e| e[:pid] }
  end

  def test_status_and_statuses_return_isolated_lost_and_live_copies
    @supervisor.start('qwen4')
    @supervisor.note_live('qwen4', id: 'chatcmpl-x', prompt_tokens: 73_000)
    live_copy = @supervisor.status('qwen4')
    live_copy[:live][:id] = 'corrupted'
    assert_equal 'chatcmpl-x', @supervisor.status('qwen4')[:live][:id]

    @supervisor.begin_request('qwen4')
    @supervisor.stop('qwen4')
    pid = @supervisor.status('qwen4')[:lost].first[:pid]

    st = @supervisor.status('qwen4')
    st[:lost][0][:pid] = 999_999
    st[:lost] << { pid: 999_999 }
    assert_equal pid, @supervisor.status('qwen4')[:lost].first[:pid]
    assert_equal 1, @supervisor.status('qwen4')[:lost].size

    all = @supervisor.statuses
    all['qwen4'][:lost][0][:pid] = 999_999
    all['qwen4'][:lost].clear
    assert_equal pid, @supervisor.status('qwen4')[:lost].first[:pid]
    assert_equal 1, @supervisor.status('qwen4')[:lost].size
  end
end
