# frozen_string_literal: true

require 'json'
require 'set'

module Citri
  module Router
    # Pure, deterministic loop detectors. No I/O and no clocks: the router owns
    # all relay behavior and the ingress/egress instances own bounded windows.
    module LoopGuard
      LOOP_MESSAGE = '[loop-guard] Détection de requêtes similaires répétées. Pensez à varier votre approche.'
      Stopped = Class.new(StandardError)
      TOOL_WINDOW = 10
      TOOL_REPS = 3
      TEXT_WINDOW = 24
      TEXT_REPS = 4

      module_function

      def jaccard(left, right)
        union = left | right
        return 0.0 if union.empty?

        (left & right).size.to_f / union.size
      end

      class Ingress
        def initialize(threshold:, similarity:)
          @threshold = threshold.to_i
          @similarity = similarity.to_f
          @window = []
        end

        def fingerprint(body)
          parsed = JSON.parse(body)
          return nil unless parsed.is_a?(Hash) && parsed['messages'].is_a?(Array)

          text = parsed['messages'].filter_map do |message|
            next unless message.is_a?(Hash)

            content = message['content']
            case content
            when String then content
            when Array then content.filter_map { |part| part['text'] if part.is_a?(Hash) && part['text'].is_a?(String) }.join(' ')
            end
          end.join(' ')
          tokens = text.downcase.scan(/\w+/).to_set
          tokens.empty? ? nil : tokens
        rescue JSON::ParserError, TypeError
          nil
        end

        def check(body)
          current = fingerprint(body)
          return false unless current

          similars = @window.count { |previous| LoopGuard.jaccard(previous, current) >= @similarity }
          guarded = similars + 1 >= @threshold
          @window << current
          @window.shift while @window.size > @threshold
          guarded
        rescue StandardError
          false
        end

        def annotate(body)
          parsed = JSON.parse(body)
          return body unless parsed.is_a?(Hash) && parsed['messages'].is_a?(Array)

          parsed['messages'] << { 'role' => 'system', 'content' => LOOP_MESSAGE }
          JSON.generate(parsed)
        rescue JSON::ParserError, TypeError
          body
        end

        def reset
          @window.clear
        end
      end

      class Egress
        def initialize
          @text_tokens = []
          @tool_calls = []
          @stopped = false
        end

        def feed(text_chunk)
          return :stop if @stopped

          text, tools = extract(text_chunk.to_s)
          tools.each do |signature|
            @tool_calls << signature
            @tool_calls.shift while @tool_calls.size > TOOL_WINDOW
            return stop if consecutive_tools >= TOOL_REPS
          end
          text.scan(/\w+/).each do |token|
            @text_tokens << token
            @text_tokens.shift while @text_tokens.size > TEXT_WINDOW * TEXT_REPS
            return stop if repeated_text?
          end
          :continue
        rescue StandardError
          :continue
        end

        def reset
          @text_tokens.clear
          @tool_calls.clear
          @stopped = false
        end

        private

        def stop
          @stopped = true
          :stop
        end

        def consecutive_tools
          return 0 if @tool_calls.empty?

          signature = @tool_calls.last
          @tool_calls.reverse.take_while { |candidate| candidate == signature }.size
        end

        def repeated_text?
          size = TEXT_WINDOW * TEXT_REPS
          return false if @text_tokens.size < size

          windows = @text_tokens.last(size).each_slice(TEXT_WINDOW).to_a
          windows.uniq.size == 1
        end

        def extract(chunk)
          payloads = payloads_in(chunk)
          return [strip_data_prefix(chunk), []] if payloads.empty?

          text = +''
          tools = []
          payloads.each do |payload|
            next unless payload.is_a?(Hash)

            Array(payload['choices']).each do |choice|
              next unless choice.is_a?(Hash)

              delta = choice['delta'].is_a?(Hash) ? choice['delta'] : {}
              message = choice['message'].is_a?(Hash) ? choice['message'] : {}
              content = delta.key?('content') ? delta['content'] : message['content']
              text << content_text(content)
              tools.concat(tool_signatures(delta['tool_calls'] || message['tool_calls']))
            end
          end
          [text, tools]
        end

        def payloads_in(chunk)
          candidates = chunk.lines.map(&:strip).reject(&:empty?).map { |line| line.sub(/\Adata:\s?/, '') }
          candidates = [chunk.strip] if candidates.empty?
          candidates.filter_map do |candidate|
            JSON.parse(candidate)
          rescue JSON::ParserError, TypeError
            nil
          end
        end

        def strip_data_prefix(chunk)
          chunk.lines.map { |line| line.sub(/\Adata:\s?/, '') }.join
        end

        def content_text(content)
          case content
          when String then content
          when Array then content.filter_map { |part| part['text'] if part.is_a?(Hash) && part['text'].is_a?(String) }.join(' ')
          else ''
          end
        end

        def tool_signatures(calls)
          Array(calls).filter_map do |call|
            next unless call.is_a?(Hash)

            function = call['function'].is_a?(Hash) ? call['function'] : {}
            arguments = normalize_arguments(function['arguments'])
            JSON.generate([function['name'].to_s, arguments])
          end
        end

        def normalize_arguments(arguments)
          return arguments unless arguments.is_a?(String)

          JSON.generate(sort_json(JSON.parse(arguments)))
        rescue JSON::ParserError, TypeError
          arguments
        end

        def sort_json(value)
          case value
          when Hash then value.keys.sort.to_h { |key| [key, sort_json(value[key])] }
          when Array then value.map { |item| sort_json(item) }
          else value
          end
        end
      end

      class LoopGuardSink
        def initialize(out, detector)
          @out = out
          @detector = detector
          @stopped = false
        end

        def write(chunk)
          raise Stopped if @stopped

          stopped = begin
            @detector.feed(chunk) == :stop
          rescue StandardError
            false
          end
          return @out.write(chunk) unless stopped

          @out.write("data: #{JSON.generate('choices' => [{ 'delta' => {}, 'finish_reason' => 'stop' }])}\n\n")
          @out.write("data: [DONE]\n\n")
          @stopped = true
          raise Stopped
        end
      end
    end
  end
end
