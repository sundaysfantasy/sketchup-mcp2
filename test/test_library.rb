# test/test_library.rb
# Handlers::Library.resolve_path!: insert_component citeste doar .skp de sub
# radacina permisa, si dupa rezolvarea legaturilor simbolice.
require "minitest/autorun"
require "tmpdir"
require "fileutils"

require_relative "../mcp_for_sketchup/mcp_for_sketchup/core/errors"
require_relative "../mcp_for_sketchup/mcp_for_sketchup/helpers/validation"
module MCPforSketchUp
  module Helpers
    module Entities; end unless defined?(Entities)
    module Units; end unless defined?(Units)
    module Operation; end unless defined?(Operation)
    module Frames; end unless defined?(Frames)
  end
end
require_relative "../mcp_for_sketchup/mcp_for_sketchup/handlers/library"

class TestLibrary < Minitest::Test
  L = MCPforSketchUp::Handlers::Library
  SE = MCPforSketchUp::Core::StructuredError

  def setup
    @base = Dir.mktmpdir
    @root = File.join(@base, "Claude")
    @outside = File.join(@base, "Altceva")
    FileUtils.mkdir_p(File.join(@root, "biblioteca"))
    FileUtils.mkdir_p(@outside)
    @ok = File.join(@root, "biblioteca", "Pompa DN80.skp")
    File.write(@ok, "")
    File.write(File.join(@outside, "x.skp"), "")
    File.write(File.join(@root, "notes.txt"), "")
  end

  def teardown
    FileUtils.rm_rf(@base)
  end

  def refused(path, pattern)
    e = assert_raises(SE) { L.resolve_path!(path, @root) }
    assert_equal(-32602, e.code)
    assert_match pattern, e.message
  end

  def test_accepts_skp_under_root
    assert_equal File.realpath(@ok), L.resolve_path!(@ok, @root)
  end

  def test_accepts_backslashes_and_case
    windowsish = @ok.tr("/", "\\")
    assert_equal File.realpath(@ok), L.resolve_path!(windowsish.sub("Claude", "claude").tr("\\", "/").sub("claude", "Claude"), @root)
    assert L.under_root?("C:\\Claude\\biblioteca\\a.skp", "C:/Claude")
    assert L.under_root?("c:/claude/a.skp", "C:/Claude")
    refute L.under_root?("C:/Claude2/a.skp", "C:/Claude")
    refute L.under_root?("C:/Claude", "C:/Claude")
  end

  def test_refuses_outside_root
    refused(File.join(@outside, "x.skp"), /must be under/)
  end

  def test_refuses_dotdot
    refused(File.join(@root, "..", "Altceva", "x.skp"), /\.\./)
  end

  def test_refuses_other_extensions
    refused(File.join(@root, "notes.txt"), /only \.skp/)
    refused(File.join(@root, "a.rb"), /only \.skp/)
  end

  def test_refuses_missing_and_empty
    refused(File.join(@root, "lipsa.skp"), /not found/)
    refused("  ", /empty/)
  end

  def test_refuses_unc
    refused("//server/share/Claude/x.skp", /absolute/)
  end

  def test_refuses_symlink_escape
    link = File.join(@root, "link.skp")
    File.symlink(File.join(@outside, "x.skp"), link)
    refused(link, /resolves outside/)
  end
end
