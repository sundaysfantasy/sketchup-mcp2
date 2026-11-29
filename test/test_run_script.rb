# test/test_run_script.rb
# Handlers::Script.run_script: verificarea inainte de rulare, un singur pas
# de Undo, limita de timp, punerea la loc a constantelor globale mutabile.
require "minitest/autorun"

require_relative "support/singleton_stubs"
require_relative "../mcp_for_sketchup/mcp_for_sketchup/core/errors"

module MCPforSketchUp
  module Core
    module Logger; end unless defined?(Logger)
  end
end

module Sketchup; end unless defined?(Sketchup)

# Vector minimal pentru X_AXIS & co. (in SketchUp: Geom::Vector3d / Point3d).
class RunScriptVec
  attr_accessor :x, :y, :z
  def initialize(x, y, z)
    @x = x
    @y = y
    @z = z
  end

  def to_a
    [@x, @y, @z]
  end

  def set!(x, y, z)
    @x = x
    @y = y
    @z = z
    self
  end
end

class RunScriptTr
  def to_a
    [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0]
  end
end

X_AXIS = RunScriptVec.new(1, 0, 0) unless defined?(X_AXIS)
Y_AXIS = RunScriptVec.new(0, 1, 0) unless defined?(Y_AXIS)
Z_AXIS = RunScriptVec.new(0, 0, 1) unless defined?(Z_AXIS)
ORIGIN = RunScriptVec.new(0, 0, 0) unless defined?(ORIGIN)
IDENTITY = RunScriptTr.new unless defined?(IDENTITY)

require_relative "../mcp_for_sketchup/mcp_for_sketchup/helpers/validation"
require_relative "../mcp_for_sketchup/mcp_for_sketchup/helpers/operation"
require_relative "../mcp_for_sketchup/mcp_for_sketchup/helpers/entities"
require_relative "../mcp_for_sketchup/mcp_for_sketchup/core/safe_script"
require_relative "../mcp_for_sketchup/mcp_for_sketchup/handlers/script"

class TestRunScript < Minitest::Test
  include SingletonStubs

  Script = MCPforSketchUp::Handlers::Script
  StructuredError = MCPforSketchUp::Core::StructuredError

  class FakeModel
    attr_reader :log, :active_entities, :selection
    def initialize
      @log = []
      @active_entities = [3, 1, 2]
      @selection = [:a]
    end

    def start_operation(name, _ui)
      @log << [:start, name]
    end

    def commit_operation
      @log << :commit
    end

    def abort_operation
      @log << :abort
    end
  end

  def setup
    @model = FakeModel.new
    m = @model
    stub_singleton(MCPforSketchUp::Helpers::Entities, :active_model!) { m }
  end

  def test_runs_in_one_operation_and_returns_value
    out = Script.run_script("code" => "[ents.sort, sel.size, model.selection.first]")
    assert_equal "[[1, 2, 3], 1, :a]", out
    assert_equal [[:start, "MCP: run_script"], :commit], @model.log
  end

  def test_string_result_as_is
    assert_equal "abc", Script.run_script("code" => "'a' + 'bc'")
  end

  def test_rejected_before_anything_runs
    e = assert_raises(StructuredError) { Script.run_script("code" => "system('calc')") }
    assert_equal(-32602, e.code)
    assert_match(/system/, e.message)
    assert_empty @model.log
  end

  def test_runtime_error_aborts
    e = assert_raises(StructuredError) { Script.run_script("code" => "ents.first.add_face(1)") }
    assert_equal(-32603, e.code)
    assert_match(/add_face/, e.message)
    assert_equal :abort, @model.log.last
  end

  def test_runtime_nomethod_on_allowed_name
    e = assert_raises(StructuredError) { Script.run_script("code" => "raise ArgumentError, 'gresit'") }
    assert_match(/ArgumentError: gresit/, e.message)
  end

  def test_timeout_stops_infinite_loop
    t = Time.now
    e = assert_raises(StructuredError) { Script.run_script("code" => "loop { 1 + 1 }", "timeout_s" => 1) }
    assert_match(/depasit 1 s/, e.message)
    assert_operator Time.now - t, :<, 5
    assert_equal :abort, @model.log.last
  end

  def test_timeout_bounds
    assert_raises(StructuredError) { Script.run_script("code" => "1", "timeout_s" => 0) }
    assert_raises(StructuredError) { Script.run_script("code" => "1", "timeout_s" => 500) }
  end

  def test_global_constants_restored
    Script.run_script("code" => "X_AXIS.x = 5; ORIGIN.z = 9; nil")
    assert_equal [1, 0, 0], X_AXIS.to_a
    assert_equal [0, 0, 0], ORIGIN.to_a
  end

  def test_constants_restored_after_error
    assert_raises(StructuredError) { Script.run_script("code" => "Y_AXIS.y = 7; raise 'x'") }
    assert_equal [0, 1, 0], Y_AXIS.to_a
  end

  def test_result_truncated
    out = Script.run_script("code" => "'a' * 30_000")
    assert_operator out.size, :<, 20_100
    assert_match(/trunchiat/, out)
  end

  def test_locals_do_not_leak_between_calls
    Script.run_script("code" => "secret = 42")
    e = assert_raises(StructuredError) { Script.run_script("code" => "secret + 1") }
    assert_match(/secret/, e.message)
  end
end
