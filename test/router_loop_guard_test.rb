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
end
