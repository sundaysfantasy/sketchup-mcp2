# Exportul pe pasi (Job) rulat cu un SketchUp simulat: randarile sunt BMP-uri
# generate, cu fundalul din BackgroundColor si cate un patrat pentru fiecare
# obiect vizibil.
require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "zlib"

module Geom
  class Transformation
    def *(_other)
      self
    end
  end

  class Point3d
    def initialize(a)
      @a = a
    end

    def transform(_tr)
      self
    end

    def to_a
      @a
    end
  end
end

module Sketchup
  class Drawingelement
    attr_reader :hidden, :material
    attr_writer :layer

    def layer
      @layer || Sketchup.model&.layer0
    end

    def hidden?
      @hidden ? true : false
    end

    def valid?
      true
    end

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
    def initialize(entities = [], owner = nil)
      @entities = entities
      @owner = owner
    end

    # Centrul: x = adancimea fata de camera (camera priveste de la origine pe +X).
    def bounds
      Struct.new(:center).new(Geom::Point3d.new([@owner.depth, 0, 0]))
    end
  end

  class Group < Drawingelement
    attr_reader :name, :definition, :rect, :entityID, :depth
    attr_writer :rect
    @@next_id = 100
    def initialize(name, rect, children = [], depth: 0)
      @name = name
      @rect = rect # [x0, y0, x1, y1] in cadrul mic
      @depth = depth
      @definition = Definition.new(children, self)
      @hidden = false
      @attrs = {}
      @entityID = (@@next_id += 1)
    end

    def get_attribute(dict, key, default = nil)
      (@attrs[dict] || {}).fetch(key, default)
    end

    def set_attribute(dict, key, value)
      (@attrs[dict] ||= {})[key] = value
    end

    def attribute_dictionary(dict)
      @attrs[dict] ? @attrs[dict].dup : nil
    end

    def delete_attribute(dict, key)
      (@attrs[dict] || {}).delete(key)
    end

    def transformation
      Geom::Transformation.new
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

  class LayerFolder
    attr_accessor :name, :folder, :folders
    attr_reader :visible

    def initialize(name, folder = nil)
      @name = name
      @folder = folder
      @folders = []
      @visible = true
      folder.folders << self if folder
    end

    def visible?
      @visible
    end

    # Necontorizat de Undo (cazul cel mai rau): extensia trebuie sa-l puna la loc singura.
    def visible=(v)
      @visible = v
    end

    def valid?
      true
    end
  end

  class Layer
    LAYER_HIDDEN_BY_DEFAULT = 0x0010
    attr_accessor :name, :folder, :page_behavior
    attr_reader :visible

    def initialize(name, folder = nil)
      @name = name
      @folder = folder
      @visible = true
      @page_behavior = 0
    end

    def visible?
      @visible
    end

    # Necontorizat de Undo (cazul cel mai rau): extensia trebuie sa-l puna la loc singura.
    def visible=(v)
      @visible = v
    end

    def valid?
      true
    end
  end

  class Layers
    include Enumerable
    attr_reader :folders

    def initialize(list)
      @list = list
      @folders = []
    end

    def each(&b)
      @list.each(&b)
    end

    def <<(l)
      @list << l
    end
  end

  # Scena: camera, tag-uri cu vizibilitate diferita de cea implicita (layers),
  # foldere ascunse, obiecte ascunse (hidden_set) daca use_hidden_objects.
  class Page
    attr_accessor :name, :camera, :layers, :layer_folders, :hidden_set
    attr_writer :use_hidden_layers, :use_hidden_objects

    def initialize(name, camera)
      @name = name
      @camera = camera
      @layers = []
      @layer_folders = []
      @hidden_set = []
      @use_hidden_layers = true
      @use_hidden_objects = false
    end

    def use_hidden_layers?
      @use_hidden_layers
    end

    def use_hidden_objects?
      @use_hidden_objects
    end

    def get_drawingelement_visibility(e)
      !@hidden_set.any? { |x| x.equal?(e) }
    end
  end

  class Pages
    include Enumerable
    def initialize
      @list = []
    end

    def <<(p)
      @list << p
    end

    def [](n)
      @list.find { |p| p.name == n }
    end

    def each(&b)
      @list.each(&b)
    end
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
    attr_accessor :camera, :fail_on_write
    attr_reader :writes, :edge_log, :mask_log
    def initialize(model)
      @model = model
      @camera = Camera.new
      @writes = 0
    end

    # Cadrul mare = cadrul mic x factor; dreptunghiurile se scaleaza; ordinea din
    # lista = ordinea de desenare (ultimul e deasupra, adica in fata).
    # RenderMode 2 (masca): materialele, fara culoarea liniilor.
    # Obiectele: culoarea liniilor cand EdgeColorMode = 1 (simplificat: tot
    # obiectul), altfel materialul, altfel gri-albastru.
    def write_image(opts)
      @writes += 1
      ro = @model.rendering_options
      mask = ro["RenderMode"] == 2
      if mask
        (@mask_log ||= []) << [ro["DisplayColorByLayer"], @model.shadow_info["DisplayShadows"]]
      else
        (@edge_log ||= []) << [ro["EdgeColorMode"], ro["ForegroundColor"].rgb]
      end
      raise "randare esuata" if @fail_on_write == @writes
      w = opts[:width]
      h = opts[:height]
      f = w / @model.small_w
      bg = @model.rendering_options["BackgroundColor"].rgb
      px = Array.new(h) { Array.new(w, bg) }
      layer_shown = lambda do |l|
        next true if l.nil?
        fo = l.folder
        ok = l.visible?
        while ok && fo
          ok = fo.visible?
          fo = fo.folder
        end
        ok
      end
      draw = lambda do |ents|
        ents.each do |e|
          next if e.hidden
          next unless layer_shown.call(e.layer)
          if e.rect
            x0, y0, x1, y1 = e.rect
            col = if !mask && ro["EdgeColorMode"] == 1 then ro["ForegroundColor"].rgb
                  elsif e.material then e.material.color.rgb
                  else [100, 120, 140]
                  end
            ((y0 * f)...((y1 + 1) * f)).each { |y| ((x0 * f)...((x1 + 1) * f)).each { |x| px[y][x] = col } }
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
    attr_reader :entities, :pages, :styles, :rendering_options, :materials, :active_view, :title, :small_w, :shadow_info

    def initialize(entities, small_w)
      @entities = entities
      @small_w = small_w
      @pages = Pages.new
      @styles = Styles.new(["Lucru", "HMI_export"])
      @rendering_options = { "BackgroundColor" => Color.new("#336699"), "DrawHorizon" => true,
                             "EdgeColorMode" => 0, "ForegroundColor" => Color.new("#00c8e6"),
                             "RenderMode" => 5, "DisplayColorByLayer" => false }
      @shadow_info = { "DisplayShadows" => true }
      @materials = Materials.new
      @active_view = View.new(self)
      @title = "test"
      @undo = nil
      @layer0 = Layer.new("Layer0")
      @layers = Layers.new([@layer0])
      @selection = []
    end

    attr_reader :commits, :layers, :layer0, :tool
    attr_accessor :selection

    def select_tool(t)
      @tool = t
    end

    def get_attribute(dict, key, default = nil)
      ((@mattrs ||= {})[dict] || {}).fetch(key, default)
    end

    def set_attribute(dict, key, value)
      ((@mattrs ||= {})[dict] ||= {})[key] = value
    end

    def active_entities
      @entities
    end

    def start_operation(_name, _disable_ui)
      @undo = []
    end

    def commit_operation
      @undo = nil
      @commits = (@commits || 0) + 1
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

MF_GRAYED = 1
MF_CHECKED = 8
MF_ENABLED = 0

# Meniu contextual simulat: tine minte intrarile si blocurile lor.
class FakeMenu
  attr_reader :items, :subs, :procs
  def initialize
    @items = {}
    @subs = {}
    @procs = {}
  end

  def add_submenu(name)
    @subs[name] = FakeMenu.new
  end

  def add_item(name, &blk)
    @items[name] = blk
    name
  end

  def set_validation_proc(item, &blk)
    @procs[item] = blk
  end

  def add_separator; end
end

class TestHmiJob < Minitest::Test
  D = SCHmiExport::Logic::ATTR_DICT

  def mark(g, tip)
    g.set_attribute(D, "dinamic", true)
    g.set_attribute(D, "tip", tip)
  end

  def unmark(g)
    g.set_attribute(D, "dinamic", false)
  end

  def setup
    @dir = Dir.mktmpdir
    floor = Sketchup::Group.new("", [0, 30, 79, 39])
    @pump = Sketchup::Group.new("1.1SPZ1", [10, 5, 19, 12], depth: 50)
    @lt = Sketchup::Group.new("1LT01", [50, 2, 53, 6], depth: 10)
    @valve = Sketchup::Group.new("2MV01", [30, 20, 33, 23], depth: 30)
    @other = Sketchup::Group.new("cot nenumit", [60, 20, 61, 21]) # numit, dar nebifat
    box = Sketchup::Group.new("", nil, [@lt]) # grup fara geometrie proprie, cu obiectul imbricat
    mark(@pump, "P")
    mark(@lt, "implicit")
    mark(@valve, "-")
    # teava statica in fata pompei: acopera coloanele 16..19 ale pompei
    @pipe = Sketchup::Group.new("", [16, 4, 22, 13])
    @model = Sketchup::Model.new([floor, @pump, box, @valve, @other, @pipe], 80)
    Sketchup.model = @model
    @page = Sketchup::Page.new("HMI", Sketchup::Camera.new)
    @model.pages << @page
    @cfg, errors = SCHmiExport::Logic.merge_config({ "latime" => 80, "inaltime" => 64, "supersampling" => 2,
                                                     "folder" => "C:/Claude/HMI/{model}", "stil" => "HMI_export" })
    assert_empty errors
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  # Folderul de iesire e redirectat temporar spre @dir (in test nu exista C:\Claude).
  def with_out_dir
    lsc = SCHmiExport::Logic.singleton_class
    origDir = SCHmiExport::Logic.method(:output_dir)
    origAllowed = SCHmiExport::Logic.method(:allowed_output?)
    dir = @dir
    lsc.send(:define_method, :output_dir) { |_p, _t, _s = nil| dir }
    lsc.send(:define_method, :allowed_output?) { |_p, _r = nil| true }
    yield
  ensure
    lsc.send(:define_method, :output_dir, origDir)
    lsc.send(:define_method, :allowed_output?, origAllowed)
  end

  # refa = numele obiectelor selectate in SketchUp (pentru "obiecte").
  def run_job(mode = "tot", refa = [])
    with_out_dir do
      all = SCHmiExport.find_all(@model.entities)
      @model.selection = all.select { |o| refa.include?(o[:name]) }.map { |o| o[:inst] }
      job = SCHmiExport.build_job(@model, @cfg, mode)
      labels = []
      until job.finished?
        labels << job.next_label
        job.step!
      end
      return [job, labels]
    end
  end

  def csv
    File.read(File.join(@dir, "pozitii.csv")).split("\r\n")
  end

  def test_full_export
    job, labels = run_job
    assert_equal job.total, labels.size
    assert_equal "Fundal: randare", labels.first
    assert_includes labels, "1.1SPZ1 run: randare"
    assert_includes labels, "2MV01: randare"
    files = Dir.children(@dir).sort
    assert_equal %w[1.1SPZ1_fault.png 1.1SPZ1_run.png 1.1SPZ1_stop.png 1LT01_alarm.png 1LT01_ok.png 2MV01.png BG.png export_hmi.json pozitii.csv], files
    # obiect la x 10..19, y 5..12 in cadrul mic, margine 2
    assert_equal "1.1SPZ1;run;1.1SPZ1_run.png;8;3;14;12;1", csv.find { |l| l.start_with?("1.1SPZ1;run") }
    assert_equal "1LT01;ok;1LT01_ok.png;48;0;8;9;3", csv.find { |l| l.start_with?("1LT01;ok") }
    assert_equal "2MV01;;2MV01.png;28;18;8;8;2", csv.find { |l| l.start_with?("2MV01") }
    # starea modelului e pusa la loc
    assert_equal "Lucru", @model.styles.selected_style.name
    assert_equal true, @model.rendering_options["DrawHorizon"]
    assert_equal [0x33, 0x66, 0x99], @model.rendering_options["BackgroundColor"].rgb
    refute @pump.hidden
    assert_nil @pump.material
    refute Dir.exist?(File.join(@dir, "_tmp"))
  end

  def test_unmarked_named_object_stays_in_background
    run_job
    refute(csv.any? { |l| l.start_with?("cot") })
    png = File.binread(File.join(@dir, "BG.png"))
    w, = png.byteslice(16, 8).unpack("NN")
    raw = Zlib::Inflate.inflate(png.byteslice(41, png.byteslice(33, 4).unpack1("N")))
    px = ->(x, y) { raw.byteslice(y * (w * 4 + 1) + 1 + x * 4, 4).unpack("C4") }
    assert_equal [100, 120, 140, 255], px.call(60, 20) # obiectul nebifat e in fundal
    assert_equal 0, px.call(12, 8)[3] # pompa bifata lipseste din fundal
  end

  def test_png_is_transparent_outside_object
    run_job
    png = File.binread(File.join(@dir, "1.1SPZ1_run.png"))
    w, h = png.byteslice(16, 8).unpack("NN")
    assert_equal [14, 12], [w, h]
    raw = Zlib::Inflate.inflate(png.byteslice(41, png.byteslice(33, 4).unpack1("N")))
    rowLen = w * 4 + 1
    corner = raw.byteslice(1, 4).unpack("C4")
    center = raw.byteslice(6 * rowLen + 1 + 6 * 4, 4).unpack("C4")
    assert_equal 0, corner[3]
    assert_equal [0x2e, 0xcc, 0x40, 255], center # suprafete: materialul starii run
  end

  def center_px(file)
    png = File.binread(File.join(@dir, file))
    w, h = png.byteslice(16, 8).unpack("NN")
    raw = Zlib::Inflate.inflate(png.byteslice(41, png.byteslice(33, 4).unpack1("N")))
    raw.byteslice((h / 2) * (w * 4 + 1) + 1 + (w / 2) * 4, 4).unpack("C4")
  end

  CYAN = [0x00, 0xc8, 0xe6].freeze

  def test_line_mode_colors_edges_not_materials
    @cfg = @cfg.merge("colorare_stari" => "linii")
    run_job
    assert_equal [0x2e, 0xcc, 0x40, 255], center_px("1.1SPZ1_run.png")
    assert_equal [0xff, 0x41, 0x36, 255], center_px("1.1SPZ1_fault.png")
    assert_equal [100, 120, 140, 255], center_px("1.1SPZ1_stop.png") # null: liniile din stil, neatinse
    mat = @model.materials[SCHmiExport::TMP_MATERIAL]                 # doar masca vopseste (magenta)
    assert(mat.nil? || mat.color.rgb == [255, 0, 255])
    assert_nil @pump.material
    log = @model.active_view.edge_log
    # ordinea randarilor (cate doua: negru, alb): BG, pompa stop/run/fault, 1LT01 ok/alarm, 2MV01
    assert_equal 14, log.size
    style = [0, CYAN]
    assert_equal [style] * 4, log[0, 4]                       # fundal + stop: culoarea din stil
    assert_equal [[1, [0x2e, 0xcc, 0x40]]] * 2, log[4, 2]     # run
    assert_equal [[1, [0xff, 0x41, 0x36]]] * 2, log[6, 2]     # fault
    assert_equal [style] * 2, log[8, 2]                       # 1LT01 ok: pus la loc dupa fault
    assert_equal [style] * 2, log[12, 2]                      # 2MV01 fara stari
    ro = @model.rendering_options
    assert_equal 0, ro["EdgeColorMode"]
    assert_equal CYAN, ro["ForegroundColor"].rgb
  end

  def test_line_mode_restores_options_on_error
    @cfg = @cfg.merge("colorare_stari" => "linii")
    @model.active_view.fail_on_write = 5 # prima randare a starii run
    e = assert_raises(RuntimeError) { run_job }
    assert_equal "randare esuata", e.message
    ro = @model.rendering_options
    assert_equal 0, ro["EdgeColorMode"]
    assert_equal CYAN, ro["ForegroundColor"].rgb
    assert_equal [0x33, 0x66, 0x99], ro["BackgroundColor"].rgb
    assert_equal "Lucru", @model.styles.selected_style.name
  end

  def test_line_mode_cancel_restores_options
    @cfg = @cfg.merge("colorare_stari" => "linii")
    with_out_dir do
      job = SCHmiExport.build_job(@model, @cfg, "tot")
      5.times { job.step! } # pana dupa randarea starii run
      job.cancel!
    end
    ro = @model.rendering_options
    assert_equal 0, ro["EdgeColorMode"]
    assert_equal CYAN, ro["ForegroundColor"].rgb
  end

  def png_px(file, x, y)
    png = File.binread(File.join(@dir, file))
    w, = png.byteslice(16, 8).unpack("NN")
    raw = Zlib::Inflate.inflate(png.byteslice(41, png.byteslice(33, 4).unpack1("N")))
    raw.byteslice(y * (w * 4 + 1) + 1 + x * 4, 4).unpack("C4")
  end

  # Pompa: x 10..19, imaginea incepe la x 8 (margine 2); teava acopera x >= 16.
  def test_occluded_part_is_transparent
    job, labels = run_job
    assert_includes labels, "Masca: randare fara obiecte"
    assert_includes labels, "1.1SPZ1: masca acoperire, randare"
    %w[stop run fault].each do |st|
      assert_equal 255, png_px("1.1SPZ1_#{st}.png", 14 - 8, 6)[3], st   # parte vizibila
      assert_equal [0, 0, 0, 0], png_px("1.1SPZ1_#{st}.png", 17 - 8, 6), st # in spatele tevii
    end
    assert_equal [0x2e, 0xcc, 0x40, 255], png_px("1.1SPZ1_run.png", 15 - 8, 6)
    assert_equal [100, 120, 140, 255], center_px("1LT01_ok.png") # neacoperit
    # randarile de masca: culoare pe tag oprita, umbre oprite; apoi totul pus la loc
    log = @model.active_view.mask_log
    assert_equal 4, log.size # baza + 3 obiecte
    assert(log.all? { |m| m == [false, false] })
    assert_equal true, @model.shadow_info["DisplayShadows"]
    assert_equal 5, @model.rendering_options["RenderMode"]
    assert_nil @pump.material
    refute @pipe.hidden
    refute(job.log.any? { |l| l.include?("acoperit") })
  end

  def test_occlusion_cut_can_be_turned_off
    @cfg = @cfg.merge("taie_acoperite" => false)
    _, labels = run_job
    refute(labels.any? { |l| l.include?("masca") })
    assert_equal [0x2e, 0xcc, 0x40, 255], png_px("1.1SPZ1_run.png", 17 - 8, 6)
    assert_nil @model.active_view.mask_log
  end

  def test_fully_hidden_object_is_reported
    @pipe.rect = [0, 0, 79, 29] # acopera tot, mai putin podeaua
    job, = run_job
    assert(job.log.any? { |l| l.include?("1.1SPZ1") && l.include?("acoperit complet") })
    assert_equal 0, center_px("1.1SPZ1_run.png")[3]
  end

  def test_mask_restores_options_on_error
    # scrieri: BG 2, masca baza 1, pompa 3 stari x 2, apoi masca pompei = a 10-a
    @model.active_view.fail_on_write = 10
    assert_raises(RuntimeError) { run_job }
    assert_equal 5, @model.rendering_options["RenderMode"]
    assert_equal true, @model.shadow_info["DisplayShadows"]
    assert_equal [0x33, 0x66, 0x99], @model.rendering_options["BackgroundColor"].rgb
    assert_nil @pump.material
    refute @lt.hidden
  end

  def test_layer_order_column
    run_job
    assert_equal "obiect;stare;fisier;x;y;latime;inaltime;ordine", csv.first
    order = csv.drop(1).map { |l| l.split(";").values_at(0, 7) }.uniq.to_h
    assert_equal({ "1.1SPZ1" => "1", "2MV01" => "2", "1LT01" => "3" }, order)
  end

  def test_partial_refused_when_occlusion_setting_changed
    run_job
    @cfg = @cfg.merge("taie_acoperite" => false)
    e = assert_raises(RuntimeError) { run_job("obiecte", ["1.1SPZ1"]) }
    assert_includes e.message, "taierea partilor acoperite"
  end

  def test_partial_refused_when_coloring_mode_changed
    run_job
    @cfg = @cfg.merge("colorare_stari" => "linii")
    e = assert_raises(RuntimeError) { run_job("obiecte", ["1.1SPZ1"]) }
    assert_includes e.message, "colorarea starilor"
  end

  def test_partial_export_redoes_only_chosen_object
    run_job
    bg = File.binread(File.join(@dir, "BG.png"))
    lt_before = File.binread(File.join(@dir, "1LT01_ok.png"))
    File.binwrite(File.join(@dir, "BG.png"), "neatins")
    @pump.rect = [12, 5, 25, 12] # pompa modificata
    job, labels = run_job("obiecte", ["1.1SPZ1"])
    refute_includes labels, "Fundal: randare"
    refute(labels.any? { |l| l.start_with?("1LT01") })
    assert_equal false, job.plan[:bg]
    assert_equal "neatins", File.binread(File.join(@dir, "BG.png"))
    assert_equal lt_before, File.binread(File.join(@dir, "1LT01_ok.png"))
    assert_equal "1.1SPZ1;run;1.1SPZ1_run.png;10;3;18;12;1", csv.find { |l| l.start_with?("1.1SPZ1;run") }
    assert_equal "1LT01;ok;1LT01_ok.png;48;0;8;9;3", csv.find { |l| l.start_with?("1LT01;ok") }
    assert_equal 6, csv.size - 1
    refute_nil bg
  end

  def test_partial_refused_when_frame_changed
    run_job
    @cfg = @cfg.merge("latime" => 96)
    e = assert_raises(RuntimeError) { run_job("obiecte", ["1.1SPZ1"]) }
    assert_includes e.message, "latimea"
  end

  def test_type_change_replaces_state_files
    run_job
    mark(@lt, "-")
    job, = run_job("obiecte", ["1.1SPZ1"])
    assert_includes job.plan[:render], "1LT01" # tip schimbat: refacut si nesectat
    refute File.exist?(File.join(@dir, "1LT01_ok.png"))
    assert File.exist?(File.join(@dir, "1LT01.png"))
  end

  def test_selection_refused_when_dynamic_list_changed
    run_job
    unmark(@valve)
    mark(@other, "-")
    e = assert_raises(RuntimeError) { run_job("obiecte", ["1.1SPZ1"]) }
    assert_includes e.message, "noi: cot nenumit"
    assert_includes e.message, "scoase: 2MV01"
    # Export complet: sterge fisierele obiectului scos, adauga noul obiect
    run_job
    refute File.exist?(File.join(@dir, "2MV01.png"))
    assert File.exist?(File.join(@dir, "cot_nenumit.png"))
    assert(csv.any? { |l| l.start_with?("cot nenumit;;cot_nenumit.png") })
  end

  def test_static_mark_keeps_files_until_full_export
    run_job
    SCHmiExport.set_mark(@model, [@valve], nil)
    assert File.exist?(File.join(@dir, "2MV01.png"))
    run_job
    refute File.exist?(File.join(@dir, "2MV01.png"))
  end

  def test_selection_without_previous_export
    e = assert_raises(RuntimeError) { run_job("obiecte", ["1.1SPZ1"]) }
    assert_includes e.message, "Export complet"
  end

  def test_selection_of_station_group_takes_objects_inside
    run_job
    box = @model.entities[2]
    @model.selection = [box]
    job = with_out_dir { SCHmiExport.build_job(@model, @cfg, "obiecte") }
    assert_equal ["1LT01"], job.plan[:render]
  end

  def test_errors_duplicates_nested_unnamed
    @other.instance_variable_set(:@name, "2mv01")
    mark(@other, "-")
    e = assert_raises(RuntimeError) { run_job }
    assert_includes e.message, "duplicate"
    unmark(@other)
    inner = Sketchup::Group.new("in", [1, 1, 2, 2])
    outer = Sketchup::Group.new("out", nil, [inner])
    mark(inner, "-")
    mark(outer, "-")
    @model.entities << outer
    e = assert_raises(RuntimeError) { run_job }
    assert_includes e.message, "interiorul"
    unmark(outer)
    nameless = Sketchup::Group.new("", [70, 1, 71, 2])
    mark(nameless, "P")
    @model.entities << nameless
    e = assert_raises(RuntimeError) { run_job }
    assert_includes e.message, "fara nume"
  end

  # Scena: un tag ascuns in scena scoate obiectele de pe el (si din grupurile de
  # pe el) din export, chiar daca acum tag-ul e vizibil.
  def test_scene_tags_decide_what_is_exported
    v5 = Sketchup::Layer.new("v5")
    @model.layers << v5
    @model.entities[2].layer = v5 # grupul care contine 1LT01
    @page.layers = [v5] # ascuns in scena (implicit vizibil)
    job, = run_job
    refute_includes job.plan[:render], "1LT01"
    refute(csv.any? { |l| l.start_with?("1LT01") })
    assert_equal true, v5.visible? # pus la loc
    # nici in fundal nu apare (tag ascuns in scena)
    png = File.binread(File.join(@dir, "BG.png"))
    w, = png.byteslice(16, 8).unpack("NN")
    raw = Zlib::Inflate.inflate(png.byteslice(41, png.byteslice(33, 4).unpack1("N")))
    assert_equal 0, raw.byteslice(4 * (w * 4 + 1) + 1 + 51 * 4, 4).unpack("C4")[3]
  end

  def test_scene_shows_tag_hidden_now_and_restores_it
    v5 = Sketchup::Layer.new("v5")
    @model.layers << v5
    @valve.layer = v5
    v5.visible = false # ascuns acum, dar vizibil in scena (nu e in page.layers)
    job, = run_job
    assert_includes job.plan[:render], "2MV01"
    assert File.exist?(File.join(@dir, "2MV01.png"))
    assert_equal false, v5.visible?
  end

  def test_scene_hidden_folder_and_hidden_objects
    f = Sketchup::LayerFolder.new("v3")
    @model.layers.folders << f
    old = Sketchup::Layer.new("v3_tevi", f)
    @model.layers << old
    @pump.layer = old
    @page.layer_folders = [f]
    @page.use_hidden_objects = true
    @page.hidden_set = [@valve]
    job, = run_job
    assert_equal ["1LT01"], job.plan[:render]
    assert_equal true, f.visible?
    refute @valve.hidden?
  end

  def test_scene_without_tags_or_missing_is_refused
    @page.use_hidden_layers = false
    e = assert_raises(RuntimeError) { run_job }
    assert_includes e.message, "tag-urile"
    @cfg = @cfg.merge("scena" => "Nu exista")
    e = assert_raises(RuntimeError) { run_job }
    assert_includes e.message, "nu exista"
  end

  def test_selection_skips_objects_not_visible_in_scene
    run_job
    v5 = Sketchup::Layer.new("v5")
    @model.layers << v5
    ghost = Sketchup::Group.new("V5_P1", [70, 1, 71, 2])
    ghost.layer = v5
    mark(ghost, "P")
    @model.entities << ghost
    @page.layers = [v5]
    job, = run_job("obiecte", ["1.1SPZ1", "V5_P1"])
    assert_equal ["1.1SPZ1"], job.plan[:render]
    assert(job.log.any? { |l| l.include?("V5_P1") && l.include?("nu se vad") })
  end

  def test_migration_of_old_marks
    old_bak = Sketchup::Group.new("V5_P2", [70, 1, 71, 2])
    old_bak.set_attribute(D, "export_bak", true)
    old_bak.set_attribute(D, "export", false)
    old_bak.set_attribute(D, "tip", "P")
    old_on = Sketchup::Group.new("v4_1.3PIT02", [72, 1, 73, 2])
    old_on.set_attribute(D, "export", true)
    old_on.set_attribute(D, "tip", "implicit")
    old_off = Sketchup::Group.new("X", [74, 1, 75, 2])
    old_off.set_attribute(D, "export", false)
    old_off.set_attribute(D, "tip", "P")
    @model.entities.concat([old_bak, old_on, old_off])
    assert_equal true, SCHmiExport.dynamic?(old_bak) # citit corect si inainte de conversie
    n = SCHmiExport.ensure_migrated(@model)
    assert_equal 3, n
    assert_equal({ "dinamic" => true, "tip" => "P" }, old_bak.attribute_dictionary(D))
    assert_equal({ "dinamic" => true, "tip" => "implicit" }, old_on.attribute_dictionary(D))
    assert_equal({ "tip" => "P", "dinamic" => false }, old_off.attribute_dictionary(D))
    assert_equal 0, SCHmiExport.ensure_migrated(@model) # o singura data
  end

  def test_set_mark_and_dynamic_rows
    SCHmiExport.set_mark(@model, [@other], "P")
    assert SCHmiExport.dynamic?(@other)
    rows = SCHmiExport.dynamic_rows(@model)
    assert_equal ["1.1SPZ1", "1LT01", "2MV01", "cot nenumit"], rows.map { |r| r["nume"] }
    assert_equal "(fara nume)", rows[1]["cale"]
    n = SCHmiExport.save_types(@model, [{ "key" => rows[3]["key"], "tip" => "-" }, { "key" => rows[0]["key"], "tip" => "P" }])
    assert_equal 1, n
    assert_equal "-", SCHmiExport.mark_of(@other)[:tip]
    SCHmiExport.set_mark(@model, [@other], nil)
    refute SCHmiExport.dynamic?(@other)
  end

  def test_context_menu_marks_selection
    @model.selection = [@other]
    menu = FakeMenu.new
    SCHmiExport.context_menu(menu)
    hmi = menu.subs["HMI"]
    assert_includes hmi.items.keys, "Static"
    assert_equal MF_GRAYED, hmi.procs["Stare: static"].call
    dyn = hmi.subs["Dinamic"]
    assert_equal %w[P implicit fara\ stari], dyn.items.keys
    dyn.items["P"].call
    assert SCHmiExport.dynamic?(@other)
    assert_equal "P", SCHmiExport.mark_of(@other)[:tip]
    # meniul arata starea si bifa tipul curent
    menu = FakeMenu.new
    SCHmiExport.context_menu(menu)
    hmi = menu.subs["HMI"]
    assert_includes hmi.items.keys, "Stare: \u2713 Dinamic (P)"
    assert_equal MF_CHECKED, hmi.subs["Dinamic"].procs["P"].call
    hmi.items["Static"].call
    refute SCHmiExport.dynamic?(@other)
    # mai multe obiecte selectate
    @model.selection = [@pump, @other]
    menu = FakeMenu.new
    SCHmiExport.context_menu(menu)
    assert_includes menu.subs["HMI"].items.keys, "Stare: 2 obiecte selectate, 1 dinamice"
    # nimic selectat -> niciun meniu
    @model.selection = []
    menu = FakeMenu.new
    SCHmiExport.context_menu(menu)
    assert_empty menu.subs
  end

  def test_show_dynamics_items
    v5 = Sketchup::Layer.new("v5")
    @model.layers << v5
    @valve.layer = v5
    v5.visible = false # nevazut acum -> nu apare
    @other.instance_variable_set(:@name, "1.1spz1")
    mark(@other, "P") # duplicat (fara majuscule)
    sc = SCHmiExport.singleton_class
    orig = SCHmiExport.method(:world_corners)
    sc.send(:define_method, :world_corners) { |_p| [] }
    SCHmiExport.show_dynamics
    items = @model.tool.instance_variable_get(:@items)
    assert_equal ["1.1SPZ1", "1LT01", "1.1spz1"], items.map { |i| i[:name] }
    assert_equal [true, false, true], items.map { |i| i[:bad] }
    assert_equal SCHmiExport::ShowTool::BAD_COLOR, items[0][:color]
  ensure
    sc.send(:define_method, :world_corners, orig) if orig
  end

  def test_cancel_restores_model
    run_job
    with_out_dir do
      job = SCHmiExport.build_job(@model, @cfg, "tot")
      3.times { job.step! }
      job.cancel!
    end
    assert_equal "Lucru", @model.styles.selected_style.name
    refute Dir.exist?(File.join(@dir, "_tmp"))
  end

  def test_missing_style_fails_early
    run_job
    cfg, = SCHmiExport::Logic.merge_config(@cfg.merge("stil" => "Nu exista"))
    with_out_dir { assert_raises(RuntimeError) { SCHmiExport.build_job(@model, cfg, "tot") } }
  end
end
