# frozen_string_literal: true

require_relative 'test_helper'
require 'citri/router/loop_guard'

class RouterLoopGuardTest < Minitest::Test
  LoopGuard = Citri::Router::LoopGuard

  def body(text = 'Repeat the same prompt')
    JSON.generate(model: 'muse', messages: [{ role: 'user', content: text }])
  end

  def tool_chunk(name = 'lookup', arguments = '{"city":"Paris"}')
    JSON.generate(choices: [{ delta: { tool_calls: [{ function: { name: name, arguments: arguments } }] } }])
  end

  def test_constants_and_jaccard
    assert_equal '[loop-guard] Détection de requêtes similaires répétées. Pensez à varier votre approche.', LoopGuard::LOOP_MESSAGE
    assert_equal 10, LoopGuard::TOOL_WINDOW
    assert_equal 3, LoopGuard::TOOL_REPS
    assert_equal 24, LoopGuard::TEXT_WINDOW
    assert_equal 4, LoopGuard::TEXT_REPS
    assert_equal 0.0, LoopGuard.jaccard(Set['a'], Set['b'])
    assert_in_delta 1.0 / 3, LoopGuard.jaccard(Set['a', 'b'], Set['b', 'c']), 0.0001
    assert_equal 1.0, LoopGuard.jaccard(Set['a'], Set['a'])
  end

  def test_ingress_detects_only_at_the_configured_threshold
    ingress = LoopGuard::Ingress.new(threshold: 5, similarity: 0.9)
    4.times { refute ingress.check(body) }
    assert ingress.check(body)
    assert_equal 5, ingress.instance_variable_get(:@window).size
  end

  def test_ingress_supports_array_content_and_bounds_its_window
    ingress = LoopGuard::Ingress.new(threshold: 3, similarity: 0.9)
    array_body = JSON.generate(messages: [{ role: 'user', content: [{ type: 'text', text: 'same words' }] }])
    4.times { ingress.check(array_body) }
    assert_equal 3, ingress.instance_variable_get(:@window).size
    refute ingress.check('not json')
  end

  def test_ingress_fingerprint_ignores_system_and_tool_messages
    ingress = LoopGuard::Ingress.new(threshold: 3, similarity: 0.9)
    history = Array.new(40) { |i| "context item #{i}" }.join(' ')
    system = 'You are a helpful assistant with a long static system prompt.'
    turn = lambda do |user_text|
      JSON.generate(model: 'muse', messages: [
        { role: 'system', content: system },
        { role: 'user', content: history },
        { role: 'assistant', content: 'Earlier assistant reply, re-injected every turn.' },
        { role: 'user', content: user_text },
        { role: 'tool', content: 'Tool result that repeats across turns.' }
      ])
    end
    # Same user turn repeated: must guard (the detector still works).
    2.times { refute ingress.check(turn.call('What is the capital of France?')) }
    assert ingress.check(turn.call('What is the capital of France?'))

    # Issue #31 false positive: near-identical history/system across turns,
    # but the user message differs. Turn-scoped fingerprinting must NOT guard.
    ingress.reset
    2.times { refute ingress.check(turn.call('What is the capital of France?')) }
    refute ingress.check(turn.call('Summarize the weather report for tomorrow')), 'near-identical context is not a loop'
    assert_equal 'idle', ingress.state, 'differing user turns must not fill the window'
  end

  def test_ingress_reports_idle_warning_and_triggered_per_mode
    ingress = LoopGuard::Ingress.new(threshold: 3, similarity: 0.9)
    assert_equal 'idle', ingress.state
    refute ingress.check(body)
    assert_equal 'idle', ingress.state, 'first occurrence: no similar in window yet'
    refute ingress.check(body)
    assert_equal 'warning', ingress.state, 'one similar in window: monitored, not triggered'
    assert ingress.check(body)
    assert_equal 'triggered', ingress.state
    assert_equal 'ingress', ingress.mode
    assert_equal 'idle', LoopGuard::Egress.new.state
    assert_equal 'egress', LoopGuard::Egress.new.mode
  end

  def test_triggered_state_latches_per_mode
    ingress = LoopGuard::Ingress.new(threshold: 3, similarity: 0.9)
    2.times { refute ingress.check(body) }
    assert ingress.check(body)
    assert_equal 'triggered', ingress.state, 'threshold reached => triggered'
    # Issue #31: "triggered once fired" — a differing turn must not walk the
    # state back down (window shift or differing fingerprint).
    refute ingress.check(JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'a completely different question' }]))
    assert_equal 'triggered', ingress.state, 'triggered latches: a differing turn does not downgrade'
    refute ingress.check(JSON.generate(model: 'muse', messages: [{ role: 'user', content: 'yet another distinct prompt' }]))
    assert_equal 'triggered', ingress.state, 'still latched after further differing turns'

    egress = LoopGuard::Egress.new
    assert_equal 'idle', egress.state
    egress.mark_stopped
    assert_equal 'triggered', egress.state, 'mark_stopped records the stop (observability wiring, issue #31)'
    assert_equal :stop, egress.feed(tool_chunk), 'a marked-stopped egress keeps reporting :stop'
    assert_equal 'triggered', egress.state, 'egress triggered latches too'
    egress.reset
    assert_equal 'idle', egress.state, 'reset is the only way back to idle'
  end

  def test_ingress_with_no_qualifying_turn_message_does_not_guard
    ingress = LoopGuard::Ingress.new(threshold: 2, similarity: 0.9)
    system_only = JSON.generate(messages: [{ role: 'system', content: 'static prompt' }])
    4.times { refute ingress.check(system_only) }
    assert_equal 'idle', ingress.state, 'no qualifying message => no window entry, never guarded'
    assert_empty ingress.instance_variable_get(:@window)
  end

  def test_annotate_appends_system_message_and_preserves_other_messages
    ingress = LoopGuard::Ingress.new(threshold: 2, similarity: 0.9)
    original = JSON.parse(body)
    annotated = JSON.parse(ingress.annotate(body))
    assert_equal original['messages'], annotated['messages'][0...-1]
    assert_equal({ 'role' => 'system', 'content' => LoopGuard::LOOP_MESSAGE }, annotated['messages'].last)
    raw = 'not json'
    assert_equal raw, ingress.annotate(raw)
  end

  def test_egress_stops_after_three_identical_tool_calls
    egress = LoopGuard::Egress.new
    2.times { assert_equal :continue, egress.feed(tool_chunk) }
    assert_equal :stop, egress.feed(tool_chunk)
  end

  def test_egress_continues_for_different_tool_calls_and_reset
    egress = LoopGuard::Egress.new
    assert_equal :continue, egress.feed(tool_chunk('one'))
    assert_equal :continue, egress.feed(tool_chunk('two'))
    assert_equal :continue, egress.feed(tool_chunk('three'))
    egress.reset
    assert_equal :continue, egress.feed(tool_chunk('three'))
  end

  def test_egress_stops_on_four_repetitions_of_a_text_window
    egress = LoopGuard::Egress.new
    sequence = Array.new(LoopGuard::TEXT_WINDOW) { |i| "token#{i}" }.join(' ')
    assert_equal :continue, egress.feed((sequence + ' ') * 3)
    assert_equal :stop, egress.feed(sequence)
  end

  # --- Phase 14: fragmented egress frames, stream-end flush, request-id ---

  def test_egress_reassembles_fragmented_sse_tool_frames_across_writes
    egress = LoopGuard::Egress.new
    frame = "data: #{tool_chunk}\n\n"
    half = frame.length / 2
    first = frame[0...half]
    second = frame[half..]
    2.times do
      assert_equal :continue, egress.feed(first)
      assert_equal :continue, egress.feed(second)
    end
    assert_equal :continue, egress.feed(first)
    assert_equal :stop, egress.feed(second)
  end

  def test_egress_reassembles_fragmented_json_tool_frames_across_writes
    egress = LoopGuard::Egress.new
    chunk = tool_chunk
    half = chunk.length / 2
    first = chunk[0...half]
    second = chunk[half..]
    2.times do
      assert_equal :continue, egress.feed(first)
      assert_equal :continue, egress.feed(second)
    end
    assert_equal :continue, egress.feed(first)
    assert_equal :stop, egress.feed(second)
  end

  def test_egress_reassembles_fragmented_sse_text_window_across_writes
    # Characterization/contract lock (plan 14-01 test 3): the RED signal is
    # conditional on unmodified code; it must be green after the carry buffer.
    egress = LoopGuard::Egress.new
    sequence = Array.new(LoopGuard::TEXT_WINDOW) { |i| "token#{i}" }.join(' ')
    frame = "data: #{JSON.generate(choices: [{ delta: { content: sequence } }])}\n\n"
    half = frame.length / 2
    first = frame[0...half]
    second = frame[half..]
    3.times do
      assert_equal :continue, egress.feed(first)
      assert_equal :continue, egress.feed(second)
    end
    assert_equal :continue, egress.feed(first)
    assert_equal :stop, egress.feed(second)
  end

  def test_egress_finish_flushes_incomplete_trailing_fragment_at_stream_end
    egress = LoopGuard::Egress.new
    sequence = Array.new(LoopGuard::TEXT_WINDOW) { |i| "token#{i}" }.join(' ')
    3.times { assert_equal :continue, egress.feed(sequence + ' ') }
    # JSON-looking incomplete fragment: held until stream end.
    assert_equal :continue, egress.feed("{#{sequence}")
    assert_equal :stop, egress.finish
  end

  def test_egress_carry_is_bounded_and_overflow_is_dropped
    egress = LoopGuard::Egress.new
    # JSON-looking fragment never completed: carry must stay bounded.
    chunk = 'x' * 1024
    200.times { assert_equal :continue, egress.feed("{#{chunk}") }
    carry_size = egress.instance_variable_get(:@carry).bytesize
    assert_operator carry_size, :<=, LoopGuard::CARRY_LIMIT,
                    "carry must stay within CARRY_LIMIT (#{LoopGuard::CARRY_LIMIT}), got #{carry_size}"
    # After overflow drop, the detector still works on subsequent complete frames.
    sequence = Array.new(LoopGuard::TEXT_WINDOW) { |i| "tok#{i}" }.join(' ')
    assert_equal :continue, egress.feed(sequence + "\n")
    assert_equal :continue, egress.finish
  end

  def test_egress_request_id_is_captured_from_sse_and_fragmented_payloads
    egress = LoopGuard::Egress.new
    frame = "data: #{JSON.generate(id: 'chatcmpl-aaa', choices: [])}\n\n"
    half = frame.length / 2
    assert_nil egress.request_id
    assert_equal :continue, egress.feed(frame[0...half])
    assert_nil egress.request_id, 'first half alone must not yield a parsed id'
    assert_equal :continue, egress.feed(frame[half..])
    assert_equal 'chatcmpl-aaa', egress.request_id
    assert_equal :continue, egress.feed("data: #{JSON.generate(id: 'chatcmpl-bbb', choices: [])}\n\n")
    assert_equal 'chatcmpl-aaa', egress.request_id, 'first id wins'
    egress.reset
    assert_nil egress.request_id
  end

  def test_loop_guard_sink_flushes_carry_on_finish_and_captures_id
    require 'stringio'
    # Case A (ID callback, fragmented across two writes).
    out = StringIO.new
    detector = LoopGuard::Egress.new
    seen = []
    sink = LoopGuard::LoopGuardSink.new(out, detector, nil, on_id: ->(id) { seen << id })
    frame = "data: #{JSON.generate(id: 'chatcmpl-sink', choices: [])}\n\n"
    half = frame.length / 2
    sink.write(frame[0...half])
    sink.write(frame[half..])
    assert_equal ['chatcmpl-sink'], seen, 'on_id fires exactly once for the completed id'
    sink.write("data: #{JSON.generate(id: 'chatcmpl-sink', choices: [])}\n\n")
    assert_equal ['chatcmpl-sink'], seen, 'same id does not fire on_id again'

    # Case B (finish flush trips detection on a held fragment).
    out = StringIO.new
    detector = LoopGuard::Egress.new
    observer = LoopGuard::Egress.new
    sink = LoopGuard::LoopGuardSink.new(out, detector, observer)
    sequence = Array.new(LoopGuard::TEXT_WINDOW) { |i| "token#{i}" }.join(' ')
    3.times { sink.write(sequence + ' ') }
    sink.write("{#{sequence}")
    refute_includes out.string, 'finish_reason', 'held fragment must not stop before finish'
    assert_raises(LoopGuard::Stopped) { sink.finish }
    assert_includes out.string, 'finish_reason'
    assert_includes out.string, 'data: [DONE]'
    assert_equal 'triggered', observer.state
    assert_nil sink.finish, 'second finish is a no-op after stop'
  end
end
