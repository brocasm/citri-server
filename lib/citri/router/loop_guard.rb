# frozen_string_literal: true

require 'json'
require 'set'

module Citri
  module Router
    # Pure, deterministic loop detectors. No I/O and no clocks: the router owns
    # all relay behavior and the ingress/egress instances own bounded windows.
    module LoopGuard
      LOOP_MESSAGE = '[loop-guard] Détection de requêtes similaires répétées. Pensez à varier votre approche.'
      # Issue #31: only the current turn's user message(s) + the most recent
      # assistant message feed the fingerprint. System prompts, re-injected
      # history and tool results are near-identical across turns and would
      # dominate Jaccard — the false-positive source.
      TURN_ROLES = %w[user assistant].freeze
      Stopped = Class.new(StandardError)
      TOOL_WINDOW = 10
      TOOL_REPS = 3
      TEXT_WINDOW = 24
      TEXT_REPS = 4
      # Bound the egress carry buffer: a never-completing JSON-looking fragment
      # must not grow without limit (review W2, phase 14). Overflow drops the
      # oldest held bytes; detection continues on subsequent complete frames.
      CARRY_LIMIT = 64 * 1024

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
          @state = 'idle'
          @triggered = false
        end

        def fingerprint(body)
          parsed = JSON.parse(body)
          return nil unless parsed.is_a?(Hash) && parsed['messages'].is_a?(Array)

          messages = parsed['messages'].select { |message| message.is_a?(Hash) && TURN_ROLES.include?(message['role']) }
          # Current turn = the last user message plus the most recent assistant
          # message before it (and any assistant output after it). Everything
          # older is re-injected history — near-identical across turns, and the
          # false-positive source (issue #31).
          last_user = messages.rindex { |message| message['role'] == 'user' }
          if last_user.nil?
            messages = []
          else
            start = last_user.positive? && messages[last_user - 1]['role'] == 'assistant' ? last_user - 1 : last_user
            messages = messages[start..]
          end
          text = messages.filter_map do |message|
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
          if guarded
            # Issue #31: "triggered once fired" — latch; only reset clears it.
            @state = 'triggered'
            @triggered = true
          elsif @triggered
            nil # latched: a differing turn does not walk the state down
          else
            @state = similars.positive? ? 'warning' : 'idle'
          end
          guarded
        rescue StandardError
          false
        end

        # :idle | :warning | :triggered — warning = monitored, similarity
        # rising, not yet triggered. Issue #31.
        def state
          @state || 'idle'
        end

        # Which detector owns this state — 'ingress' or 'egress' (issue #31).
        def mode
          'ingress'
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
          @state = 'idle'
          @triggered = false
        end
      end

      class Egress
        attr_reader :request_id

        def initialize
          @text_tokens = []
          @tool_calls = []
          @stopped = false
          @carry = +''
          @request_id = nil
        end

        def feed(text_chunk)
          return :stop if @stopped

          @carry << text_chunk.to_s
          process_carry(flush: false)
          return :stop if @stopped
          :continue
        rescue StandardError
          :continue
        end

        # Stream end: process whatever the carry buffer still holds as one
        # final unit (held fragments only reach here at stream end).
        def finish
          return :stop if @stopped

          process_carry(flush: true)
          return :stop if @stopped
          :continue
        rescue StandardError
          :continue
        end

        def reset
          @text_tokens.clear
          @tool_calls.clear
          @stopped = false
          @carry.clear
          @request_id = nil
        end

        # :idle | :triggered for egress (no intermediate warning state: the
        # detectors only trip). Issue #31.
        def state
          @stopped ? 'triggered' : 'idle'
        end

        # Issue #31 observability: the router keeps one detector for the
        # /control/status payload; per-request detectors report their stop
        # back here so the state is observable (finding 1).
        def mark_stopped
          @stopped = true
          nil
        end

        # Which detector owns this state — 'ingress' or 'egress' (issue #31).
        def mode
          'egress'
        end

        private

        # Slice complete newline-terminated lines out of the carry buffer and
        # process them; the residual after the last "\n" is processed eagerly
        # when it is plain text (does not look like JSON) or already parses as
        # complete JSON, and held otherwise until completed by a later write.
        # Deliberate contract (plan 14-01): a write boundary inside the
        # 'data: ' prefix (residual like "da") fails the JSON-shape check and
        # is processed eagerly as plain text, NOT held — do not "fix" this.
        def process_carry(flush:)
          units = []
          if flush
            units << @carry.dup unless @carry.empty?
            @carry.clear
          else
            while (index = @carry.index("\n"))
              units << @carry.slice!(0..index)
            end
            unless @carry.empty?
              stripped = @carry.strip.sub(/\Adata:\s?/, '')
              if !stripped.start_with?('{', '[')
                units << @carry.dup
                @carry.clear
              else
                begin
                  JSON.parse(stripped)
                  units << @carry.dup
                  @carry.clear
                rescue JSON::ParserError, TypeError
                  # incomplete JSON-looking fragment: hold until next write,
                  # bounded by CARRY_LIMIT (drop oldest on overflow).
                  if @carry.bytesize > CARRY_LIMIT
                    @carry = +''
                    warn("citri-server: loop guard egress carry exceeded #{CARRY_LIMIT} bytes; held fragment dropped")
                  end
                end
              end
            end
          end

          units.each do |unit|
            text, tools = extract(unit)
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
          end
          nil
        end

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

            # Attribution source (R-63): the first response id wins, exactly
            # once. The engine reports this same id in observer events and
            # /metrics live/requests rows.
            if @request_id.nil? && payload['id'].is_a?(String) && !payload['id'].empty?
              @request_id = payload['id']
            end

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
        def initialize(out, detector, observer = nil, on_id: nil)
          @out = out
          @detector = detector
          @observer = observer
          @stopped = false
          @on_id = on_id
          @captured_id = nil
        end

        def write(chunk)
          raise Stopped if @stopped

          stopped = begin
            @detector.feed(chunk) == :stop
          rescue StandardError
            false
          end
          # A chunk may carry the response id and trip detection at once:
          # capture the id even on the stop path.
          capture_id
          return @out.write(chunk) unless stopped

          stop_stream!
        end

        # Stream end: flush the detector's carry buffer. If the held fragment
        # trips detection, emit the same synthetic stop sequence as write.
        def finish
          return nil if @stopped

          stopped = begin
            @detector.finish == :stop
          rescue StandardError
            false
          end
          capture_id
          stop_stream! if stopped
          nil
        end

        private

        def stop_stream!
          @observer&.mark_stopped
          @out.write("data: #{JSON.generate('choices' => [{ 'delta' => {}, 'finish_reason' => 'stop' }])}\n\n")
          @out.write("data: [DONE]\n\n")
          @stopped = true
          raise Stopped
        end

        def capture_id
          return nil if @on_id.nil?
          return nil unless @detector.respond_to?(:request_id)

          id = @detector.request_id
          return nil if id.nil? || id == @captured_id

          @captured_id = id
          @on_id.call(id)
          nil
        rescue StandardError
          nil
        end
      end
    end
  end
end
