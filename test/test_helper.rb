# frozen_string_literal: true

require 'minitest/autorun'
require 'json'
require 'stringio'
require 'tmpdir'
require 'fileutils'
require 'citri/dashboard'

# Test containers have no outbound network: a live RubyGems.get would block
# 5 s (open timeout) per gem, so every Recorder#snapshot costs ~10 s before
# returning all-nil updates. Stub the hardened client globally; Recorder
# rescues transport errors into all-nil update status, which is exactly the
# production failure path. Tests that care about update payloads inject
# rubygems_http_get per instance (see info_test.rb).
module Net
  class HTTP
    class << self
      alias_method :__citri_test_real_start, :start
      # Test containers have no outbound network: any external connection
      # blocks 5 s in open_timeout. Recorder#snapshot does 2 live rubygems.org
      # checks per instance, so each SSE body/emit call cost ~10 s (4 SseTest
      # failures + recorder_test.rb at ~10 s/test => full `rake test` > 300 s).
      # Stub #start to fail fast on non-loopback hosts; loopback is passed to
      # the real client so local-server tests keep working.
      def start(*args, **opts, &blk)
        host = args.first.to_s
        loopback = ['127.0.0.1', 'localhost', '::1'].include?(host)
        return __citri_test_real_start(*args, **opts, &blk) if loopback

        raise Net::OpenTimeout, "stubbed in tests: no outbound network (#{host})"
      end
    end
  end
end

# Schema key sets (C §6.1), sorted for exact-key assertions.
ENTRY_KEYS = %i[id time duration_s finish prompt_tokens cached_tokens output_tokens
                prompt_ms decode_ms prefill_tok_s decode_tok_s error_class
                drafts_offered drafts_accepted cache_key conversation_id
                cache_session cache_cause].sort.freeze
LIVE_KEYS = %i[state busy id elapsed_s prompt_tokens prompt_processed prompt_total
               max_output_tokens output_pieces tok_s phase park cached_tokens
               predicted_ms predicted_n].sort.freeze
ACTIVE_KEYS = %i[cached_tokens elapsed_s id max_output_tokens output_pieces park phase
                 progressing prompt_processed prompt_tokens prompt_total state tok_s
                 predicted_ms predicted_n].sort.freeze
TOTALS_KEYS = %i[requests prompt_tokens cached_tokens output_tokens cold_cache_total prompt_ms
                 decode_ms drafts_offered drafts_accepted].sort.freeze
STATS_KEYS = %i[mean median p95 min max n].sort.freeze
TOP_LEVEL_KEYS = %i[active engine finish_counts info live requests requests_kept stats
                    system time totals].sort.freeze

# Duck-typed Citri engine stand-in. `observe: false` makes respond_to?(:observe)
# return false so the recorder raises ArgumentError.
class FakeEngine
  attr_reader :observers, :model_id, :context_size

  def initialize(model_id: 'TestModel', context_size: 8192,
                 properties: { modalities: { vision: true } }, observe: true)
    @observers = []
    @model_id = model_id
    @context_size = context_size
    @properties = properties
    @no_observe = !observe
  end

  def properties
    raise RuntimeError, 'boom' if @properties == :raise

    @properties || {}
  end

  def respond_to?(name, include_private = false)
    return false if name == :observe && @no_observe

    super
  end

  # `observe: false` must also make this method invisible, so respond_to? and
  # the actual call agree.
  def observe(&block)
    raise NoMethodError, 'engine does not support observe' if @no_observe

    @observers << block
    self
  end

  def emit(event, fields)
    @observers.each { |observer| observer.call(event, fields) }
  end
end

# Deterministic clock for monotonic/wall injection.
class FakeClock
  def initialize(now = 0.0)
    @now = now
    @mutex = Mutex.new
  end

  def call
    @mutex.synchronize { @now }
  end

  def advance(seconds)
    @mutex.synchronize { @now += seconds }
  end
end

# Inner app lambda capturing calls/env (used by middleware tests, Wave 2).
def build_recording_app(calls = [])
  lambda do |env|
    calls << env
    [200, { 'content-type' => 'text/plain' }, ['inner']]
  end
end

# Silence $stderr (expected `warn` output from stale-start handling etc.).
def quiet
  old = $stderr
  $stderr = StringIO.new
  begin
    yield
  ensure
    $stderr = old
  end
end
