# mcp_for_sketchup/mcp_for_sketchup/handlers/script.rb
#
# run_script: Ruby verificat de Core::SafeScript (lista alba de metode si
# constante), rulat ca un singur pas de Undo, cu limita de timp. Nu depinde de
# poarta eval_enabled: tot ce poate face e sa modifice modelul.
module MCPforSketchUp
  module Handlers
    module Script
      V = MCPforSketchUp::Helpers::Validation
      SafeScript = MCPforSketchUp::Core::SafeScript

      REJECTED_CODE = -32602
      DEFAULT_TIMEOUT = 30
      MAX_TIMEOUT = 120
      MAX_RESULT = 20_000
      CHECK_EVERY = 2_000

      class Timeout < StandardError; end

      # Obiect gol: self-ul scriptului. Doar metodele din lista alba trec de
      # verificare, deci nu conteaza ce mosteneste.
      def self.make_binding(model)
        sandbox = Object.new
        sandbox.instance_eval do
          model = model
          ents = model.active_entities
          sel = model.selection
          [model, ents, sel] # folosite, ca Ruby sa nu avertizeze
          binding
        end
      end

      # Constantele globale permise sunt obiecte mutabile (X_AXIS.length = 5
      # le-ar strica pentru toate extensiile); le punem la loc dupa script.
      CONSTANT_NAMES = %i[X_AXIS Y_AXIS Z_AXIS ORIGIN IDENTITY].freeze

      def self.snapshot_constants
        CONSTANT_NAMES.select { |n| Object.const_defined?(n) }.to_h { |n| [n, Object.const_get(n).to_a] }
      end

      def self.restore_constants(snap)
        snap.each do |n, values|
          obj = Object.const_get(n)
          next if obj.to_a == values
          if n == :IDENTITY
            obj.set!(Geom::Transformation.new(values))
          else
            obj.set!(*values)
          end
        end
      end

      def self.with_time_limit(seconds)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
        count = 0
        tp = TracePoint.new(:line, :b_call) do
          count += 1
          if (count % CHECK_EVERY).zero? && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            raise Timeout, "scriptul a depasit #{seconds} s si a fost oprit; modelul a ramas neschimbat"
          end
        end
        tp.enable
        begin
          yield
        ensure
          tp.disable
        end
      end

      # Orice exceptie din codul scriptului (si SyntaxError, SystemExit) devine
      # raspuns de eroare; Operation.run anuleaza apoi operatia.
      def self.evaluate(code, b, timeout)
        with_time_limit(timeout) { eval(code, b, "run_script", 1) } # rubocop:disable Security/Eval
      rescue MCPforSketchUp::Core::StructuredError, NoMemoryError, SignalException
        raise
      rescue Exception => e # rubocop:disable Lint/RescueException
        raise MCPforSketchUp::Core::StructuredError.new(-32603, "#{e.class}: #{e.message}")
      end

      def self.run_script(params)
        code = V.require_string(params, "code")
        timeout = params.key?("timeout_s") ? params["timeout_s"] : DEFAULT_TIMEOUT
        unless timeout.is_a?(Integer) && timeout.between?(1, MAX_TIMEOUT)
          raise MCPforSketchUp::Core::StructuredError.new(REJECTED_CODE, "timeout_s must be an integer 1..#{MAX_TIMEOUT}")
        end
        begin
          SafeScript.check!(code)
        rescue SafeScript::Rejected => e
          raise MCPforSketchUp::Core::StructuredError.new(REJECTED_CODE, "run_script refused the code: #{e.message}")
        end

        model = MCPforSketchUp::Helpers::Entities.active_model!
        consts = snapshot_constants
        result = nil
        begin
          MCPforSketchUp::Helpers::Operation.run(model, "MCP: run_script") do
            b = make_binding(model)
            result = evaluate(code, b, timeout)
            nil
          end
        ensure
          restore_constants(consts)
        end
        text = result.is_a?(String) ? result : result.inspect
        text.size > MAX_RESULT ? "#{text[0, MAX_RESULT]}... (trunchiat, #{text.size} caractere)" : text
      end
    end
  end
end
