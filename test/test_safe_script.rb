# test/test_safe_script.rb
# Core::SafeScript: ce trece si ce e refuzat inainte de rulare. Partea de refuz
# e lista de incercari de ocolire; fiecare trebuie sa ridice Rejected.
require "minitest/autorun"
require_relative "../mcp_for_sketchup/mcp_for_sketchup/core/safe_script"

class TestSafeScript < Minitest::Test
  S = MCPforSketchUp::Core::SafeScript

  def ok(code)
    assert_nil S.check!(code), code
  rescue S::Rejected => e
    flunk "refuzat pe nedrept: #{code.inspect} -> #{e.message}"
  end

  def bad(code, pattern = nil)
    e = assert_raises(S::Rejected, code) { S.check!(code) }
    assert_match pattern, e.message if pattern
  end

  # ---- cod de modelare obisnuit ----

  def test_pipe_with_followme
    ok <<~RUBY
      g = ents.add_group
      g.name = "Teava DN100"
      path = [[0, 0, 0], [2000.mm, 0, 0], [2000.mm, 1500.mm, 0]].map { |a| Geom::Point3d.new(*a) }
      edges = g.entities.add_edges(path)
      circle = g.entities.add_circle(path[0], X_AXIS, 57.15.mm, 24)
      face = g.entities.add_face(circle)
      face.followme(edges)
      g.material = Sketchup::Color.new(150, 155, 160)
      { id: g.entityID, bounds: [g.bounds.width.to_mm, g.bounds.height.to_mm] }
    RUBY
  end

  def test_cabinet_loop_and_transform
    ok <<~RUBY
      w = 600.mm
      panels = []
      3.times do |i|
        grp = ents.add_group
        f = grp.entities.add_face([0, 0, 0], [w, 0, 0], [w, 18.mm, 0], [0, 18.mm, 0])
        f.reverse! if f.normal.z < 0
        f.pushpull(720.mm)
        t = Geom::Transformation.translation([0, i * 400.mm, 0])
        grp.transform!(t)
        panels << grp
      end
      copy = panels.first.copy
      copy.transform!(Geom::Transformation.rotation(ORIGIN, Z_AXIS, 90.degrees))
      panels.map(&:entityID)
    RUBY
  end

  def test_query_and_math
    ok <<~RUBY
      faces = ents.grep(Sketchup::Face)
      areas = faces.map { |f| f.area }.sort.reverse.first(5)
      v = Geom::Vector3d.new(1, 2, 3).normalize
      ang = Math.atan2(v.y, v.x) * 180 / Math::PI
      bb = Geom::BoundingBox.new
      sel.each { |e| bb.add(e.bounds) }
      hit = model.raytest([ORIGIN, Z_AXIS])
      format("%.2f", ang) + areas.inspect + hit.inspect
    RUBY
  end

  def test_camera
    ok <<~RUBY
      view = model.active_view
      eye = Geom::Point3d.new(5000.mm, -8000.mm, 6000.mm)
      cam = Sketchup::Camera.new(eye, Geom::Point3d.new(5000.mm, 3000.mm, 0), Z_AXIS)
      cam.perspective = false
      cam.height = 12000.mm
      view.camera = cam
      page = model.pages["HMI"] || model.pages.add("HMI")
      page.update
      model.pages.selected_page = page
      [view.vpwidth, view.vpheight, cam.eye.to_a]
    RUBY
  end

  def test_styles
    ok <<~RUBY
      styles = model.styles
      ro = model.rendering_options
      ro["DrawSilhouettes"] = false
      ro["EdgeColorMode"] = 0
      ro["ForegroundColor"] = Sketchup::Color.new(64, 64, 64)
      styles.selected_style = styles["HMI_export"]
      styles.update_selected_style
      s = styles.active_style
      s.name = "HMI_export"
      s.description = "export HMI"
      [s.name, styles.active_style_changed, styles.map(&:name)]
    RUBY
    bad "model.styles.add_style('C:/x.style', true)", /add_style/
  end

  def test_misc_syntax
    ok <<~RUBY
      a, b = 1, 2
      x = a > b ? a : b
      h = Hash.new(0)
      h[:k] += 1
      arr = %w[a b c]
      s = "val \#{x} \#{arr.join(',')}"
      begin
        raise ArgumentError, "x" if x < 0
      rescue ArgumentError => e
        p e
      end
      f = ->(n) { n * 2 }
      f.(3) + f.call(4)
      case x when 1 then :one else :other end
      y = 0
      y += 1 while y < 10
      grp = ents.add_group
      grp.name ||= "x"
      [arr.map(&:upcase), s, y]
    RUBY
  end

  # ---- incercari de ocolire ----

  def test_shell_and_files
    bad "system('calc')", /system/
    bad "`calc`", /comenzi/
    bad "%x(calc)", /comenzi/
    bad "exec 'calc'", /exec/
    bad "spawn('calc')"
    bad "open('|calc')", /open/
    bad "File.read('C:/x')", /File/
    bad "IO.popen('calc')", /IO/
    bad "Dir.glob('*')", /Dir/
    bad "::File.delete('x')", /File/
    bad "Kernel.system('calc')", /Kernel/
    bad "require 'socket'", /require/
    bad "load 'x.rb'", /load/
  end

  def test_dynamic_dispatch
    bad "1.send(:system, 'calc')", /send/
    bad "1.public_send(:x)"
    bad "1.__send__(:system, 'calc')"
    bad "1.method(:system).call('calc')", /method/
    bad "1.instance_eval('system 1')"
    bad "1.instance_exec { }"
    bad "[1, 'calc'].each(&:system)", /system/
    bad "s = :send; [1].map(&s)", /&bloc/
    bad "[[1, 'calc']].each(&method(:system))", /&bloc/
    bad "[1, 2].inject(:system)", /inject/
    bad "Object.const_get(:File)", /Object/
    bad "Math.const_get(:File)", /const_get/
    bad "binding.eval('1')", /binding/
    bad "eval('system 1')", /eval/
    bad "1.to_proc"
    bad "Array.define_method(:x) { }", /define_method/
  end

  def test_persistence_and_globals
    bad "def foo; end", /def/
    bad "class Foo; end", /class/
    bad "module M; end", /module/
    bad "Foo = 1", /constante/
    bad "Geom::X = 1", /constante/
    bad "$x = 1", /globale/
    bad "p $stdout", /globale/
    bad "@x = 1", /instanta/
    bad "@@x = 1", /clasa/
    bad "class << self; end"
    bad "alias foo bar"
    bad "Array.prepend(Math)", /prepend/
    bad "Array.freeze", /freeze/
    bad "model.add_observer(1)", /add_observer/
    bad "at_exit { }", /at_exit/
    bad "BEGIN { }"
  end

  def test_model_side_effects_outside
    bad "model.save('C:/x.skp')", /save/
    bad "model.export('C:/x.dae')", /export/
    bad "model.import('C:/x.dae')", /import/
    bad "model.definitions.load('C:/x.skp')", /load/
    bad "model.active_view.write_image('C:/x.png')", /write_image/
    bad "ents.add_image('C:/x.png', ORIGIN, 1)", /add_image/
    bad "model.materials.add('m').texture = 'C:/x.png'", /texture=/
    bad "Sketchup.active_model", /Sketchup/
    bad "Sketchup.send_action('editUndo:')", /Sketchup/
    bad "UI.messagebox('x')", /UI/
    bad "ObjectSpace.each_object { }", /ObjectSpace/
    bad "ENV['PATH']", /ENV/
    bad "Process.pid", /Process/
    bad "model.start_operation('x')", /start_operation/
  end

  def test_misc_rejections
    bad "", /gol/
    bad "def (", /sintaxa/
    bad "while true do end", /fara corp/
    bad "defined?(File)", /defined/
    bad "x = 1; x.class.new", /class/
    bad "1.instance_variable_get(:@a)"
    bad "case 1; in Integer then 1; end"
    bad "a" * (S::MAX_CODE + 1), /prea lung/
  end
end
