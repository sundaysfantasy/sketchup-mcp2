# Exportul pe pasi (Job) rulat cu un SketchUp simulat: randarile sunt BMP-uri
# generate, cu fundalul din BackgroundColor si cate un patrat pentru fiecare
# obiect vizibil.
require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "zlib"

module Sketchup
  class Drawingelement
    attr_reader :hidden, :material

    def hidden=(v)
      Sketchup.model&.record(self, :@hidden, @hidden)
      @hidden = v
    end

    def material=(m)
      Sketchup.model&.record(self, :@material, @material)
      @material = m
    end
  end

  class Face < Drawingelement; end

  class Definition
    attr_reader :entities
    def initialize(entities = [])
      @entities = entities
    end
  end

  class Group < Drawingelement
    attr_reader :name, :definition, :rect
    def initialize(name, rect, children = [])
      @name = name
      @rect = rect # [x0, y0, x1, y1] in cadrul mic
      @definition = Definition.new(children)
      @hidden = false
    end
  end

  class ComponentInstance < Group; end

  class Color
    attr_reader :rgb
    def initialize(s)
      @rgb = [s[1, 2], s[3, 2], s[5, 2]].map { |h| h.to_i(16) }
    end
  end

  class Camera
    attr_accessor :eye, :target, :up, :fov, :height
    attr_writer :perspective
    def initialize(eye = [0, 0, 0], target = [1, 0, 0], up = [0, 0, 1])
      @eye = eye
      @target = target
      @up = up
      @perspective = true
      @fov = 35.0
    end

    def perspective?
      @perspective
    end
  end

  class Style
    attr_reader :name
    def initialize(name)
      @name = name
    end
  end

  class Styles
    include Enumerable
    attr_accessor :selected_style, :active_style_changed
    def initialize(names)
      @list = names.map { |n| Style.new(n) }
      @selected_style = @list.first
      @active_style_changed = false
    end

    def [](n)
      @list.find { |s| s.name == n }
    end

    def each(&b)
      @list.each(&b)
    end

    def update_selected_style
      @active_style_changed = false
    end
  end

  class Pages
    include Enumerable
    def [](_n)
      nil
    end

    def each; end
  end

  class Materials
    def initialize
      @m = {}
    end

    def [](n)
      @m[n]
    end

    def add(n)
      @m[n] = Struct.new(:name, :color).new(n)
    end
  end

  class View
    attr_accessor :camera
    attr_reader :writes
    def initialize(model)
      @model = model
      @camera = Camera.new
      @writes = 0
    end

    # Cadrul mare = cadrul mic x factor; dreptunghiurile se scaleaza.
    def write_image(opts)
      @writes += 1
      w = opts[:width]
      h = opts[:height]
      f = w / @model.small_w
      bg = @model.rendering_options["BackgroundColor"].rgb
      px = Array.new(h) { Array.new(w, bg) }
      draw = lambda do |ents|
        ents.each do |e|
          next if e.hidden
          if e.rect
            x0, y0, x1, y1 = e.rect
            ((y0 * f)...((y1 + 1) * f)).each { |y| ((x0 * f)...((x1 + 1) * f)).each { |x| px[y][x] = [100, 120, 140] } }
          end
          draw.call(e.definition.entities)
        end
      end
      draw.call(@model.entities)
      stride = ((w * 24 + 31) / 32) * 4
      data = px.reverse.map { |row| row.map { |r, g, b| [b, g, r].pack("C3") }.join.b + ("\x00" * (stride - w * 3)).b }.join.b
      header = "BM".b + [54 + data.bytesize, 0, 54].pack("VVV") +
               [40, w, h, 1, 24, 0, data.bytesize, 0, 0, 0, 0].pack("Vl<l<vvVVl<l<VV")
      File.binwrite(opts[:filename], header + data)
      true
    end
  end

  class Model
    attr_reader :entities, :pages, :styles, :rendering_options, :materials, :active_view, :title, :small_w

    def initialize(entities, small_w)
      @entities = entities
      @small_w = small_w
      @pages = Pages.new
      @styles = Styles.new(["Lucru", "HMI_export"])
      @rendering_options = { "BackgroundColor" => Color.new("#336699"), "DrawHorizon" => true }
      @materials = Materials.new
      @active_view = View.new(self)
      @title = "test"
      @undo = nil
    end

    def start_operation(_name, _disable_ui)
      @undo = []
    end

    def abort_operation
      @undo.reverse_each { |obj, ivar, old| obj.instance_variable_set(ivar, old) }
      @undo = nil
    end

    def record(obj, ivar, old)
      @undo << [obj, ivar, old] if @undo
    end
  end

  def self.model
    @model
  end

  def self.model=(m)
    @model = m
  end

  def self.active_model
    @model
  end
end

require_relative "../hmi_export/sc_hmi_export/logic"
module SCHmiExport
  # main.rb fara meniu: incarcat cu UI simulat
end
module UI
  def self.menu(_n)
    o = Object.new
    def o.add_submenu(_n)
      self
    end

    def o.add_item(_n); end
    o
  end
end
def file_loaded?(_f)
  true
end
require_relative "../hmi_export/sc_hmi_export/main"

class TestHmiJob < Minitest::Test
  def setup
    @dir = Dir.mktmpdir
    floor = Sketchup::Group.new("", [0, 30, 79, 39])
    pump = Sketchup::Group.new("HMI_P01", [10, 5, 19, 12])
    nested = Sketchup::Group.new("HMI_LT01", [50, 2, 53, 6])
    box = Sketchup::Group.new("cutie", nil, [nested]) # grup fara geometrie proprie, cu obiectul HMI imbricat
    @model = Sketchup::Model.new([floor, pump, box], 80)
    Sketchup.model = @model
    @cfg, errors = SCHmiExport::Logic.merge_config({ "latime" => 80, "inaltime" => 64, "supersampling" => 2,
                                                     "folder" => "C:/Claude/HMI/{model}", "stil" => "HMI_export" })
    assert_empty errors
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def run_job
    job = SCHmiExport::Job.new(@cfg)
    job.instance_variable_set(:@out_dir, @dir)
    labels = []
    until job.finished?
      labels << job.next_label
      job.step!
    end
    [job, labels]
  end

  def test_full_export
    job, labels = run_job
    assert_equal job.total, labels.size
    assert_equal "Fundal: randare", labels.first
    assert_includes labels, "P01 run: randare"
    files = Dir.children(@dir).sort
    assert_equal %w[BG.png LT01_alarm.png LT01_ok.png P01_fault.png P01_run.png P01_stop.png pozitii.csv], files
    csv = File.read(File.join(@dir, "pozitii.csv")).split("\r\n")
    p01 = csv.find { |l| l.start_with?("P01;run") }
    # obiect la x 10..19, y 5..12 in cadrul mic, margine 2
    assert_equal "P01;run;P01_run.png;8;3;14;12", p01
    # starea modelului e pusa la loc
    assert_equal "Lucru", @model.styles.selected_style.name
    assert_equal true, @model.rendering_options["DrawHorizon"]
    assert_equal [0x33, 0x66, 0x99], @model.rendering_options["BackgroundColor"].rgb
    refute @model.entities[1].hidden
    assert_nil @model.entities[1].material
    refute Dir.exist?(File.join(@dir, "_tmp"))
    assert_equal "LT01;ok;LT01_ok.png;48;0;8;9", csv.find { |l| l.start_with?("LT01;ok") }
  end

  def test_png_is_transparent_outside_object
    run_job
    png = File.binread(File.join(@dir, "P01_run.png"))
    w, h = png.byteslice(16, 8).unpack("NN")
    assert_equal [14, 12], [w, h]
    raw = Zlib::Inflate.inflate(png.byteslice(41, png.byteslice(33, 4).unpack1("N")))
    rowLen = w * 4 + 1
    corner = raw.byteslice(1, 4).unpack("C4")
    center = raw.byteslice(6 * rowLen + 1 + 6 * 4, 4).unpack("C4")
    assert_equal 0, corner[3]
    assert_equal [100, 120, 140, 255], center
  end

  def test_cancel_restores_model
    job = SCHmiExport::Job.new(@cfg)
    job.instance_variable_set(:@out_dir, @dir)
    3.times { job.step! }
    job.cancel!
    assert_equal "Lucru", @model.styles.selected_style.name
    refute Dir.exist?(File.join(@dir, "_tmp"))
  end

  def test_missing_style_fails_early
    cfg, = SCHmiExport::Logic.merge_config(@cfg.merge("stil" => "Nu exista"))
    assert_raises(RuntimeError) { SCHmiExport::Job.new(cfg) }
  end
end
