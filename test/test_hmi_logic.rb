require "minitest/autorun"
require "zlib"
require_relative "../hmi_export/sc_hmi_export/logic"

class TestHmiLogic < Minitest::Test
  L = SCHmiExport::Logic

  def test_parse_name
    assert_equal({ tag: "P01", type: "P" }, L.parse_name("HMI_P01"))
    assert_equal({ tag: "FT01", type: "FT" }, L.parse_name(" HMI_ft01 "))
    assert_nil L.parse_name("P01")
    assert_nil L.parse_name("HMI_")
    assert_nil L.parse_name("HMI_P01_run")
  end

  def test_states
    assert_equal %w[stop run fault], L.states_for("P").map(&:first)
    assert_equal %w[ok alarm], L.states_for("FT").map(&:first)
    stari = { "v" => [{ "nume" => "open", "culoare" => "#00ff00" }], "implicit" => [{ "nume" => "x", "culoare" => nil }] }
    assert_equal [["open", "#00ff00"]], L.states_for("V", stari)
    assert_equal [["x", nil]], L.states_for("P", stari)
  end

  def test_prefix
    assert_equal({ tag: "P01", type: "P" }, L.parse_name("SC_P01", "SC_"))
    assert_nil L.parse_name("HMI_P01", "SC_")
  end

  def test_config_defaults_and_override
    cfg, errors = L.merge_config({ "latime" => 1200 })
    assert_empty errors
    assert_equal 1200, cfg["latime"]
    assert_equal 864, cfg["inaltime"]
    assert_equal true, cfg["fundal_transparent"]
  end

  def test_config_errors
    _, errors = L.merge_config({ "latime" => "mare", "prefix" => "", "fundal_transparent" => "da",
                                 "stari" => { "implicit" => [{ "nume" => "ok", "culoare" => "rosu" }, { "nume" => "ok", "culoare" => nil }] } })
    assert_equal 5, errors.size, errors.inspect
    _, errors = L.merge_config({ "stari" => { "P" => [] } })
    assert_equal 1, errors.size
  end

  def test_default_config_is_valid_json_roundtrip
    require "json"
    cfg, errors = L.merge_config(JSON.parse(JSON.generate(L::DEFAULT_CONFIG)))
    assert_empty errors
    assert_equal "C:/Claude/HMI/parlament_v2", L.output_dir(cfg["folder"], "parlament_v2")
    assert_equal "C:/Claude/HMI/model", L.output_dir(cfg["folder"], "")
  end

  def test_allowed_output
    assert L.allowed_output?("C:\\Claude\\HMI\\parlament")
    assert L.allowed_output?("c:/claude")
    refute L.allowed_output?("C:\\Claude2\\x")
    refute L.allowed_output?("C:\\Claude\\..\\Windows")
    refute L.allowed_output?("D:\\HMI")
    refute L.allowed_output?("")
  end

  # BMP 24 biti; pixels[y][x] = [r, g, b], y = 0 sus.
  def bmp(pixels, top_down: false)
    h = pixels.size
    w = pixels[0].size
    stride = ((w * 24 + 31) / 32) * 4
    rows = pixels.map { |row| row.map { |r, g, b| [b, g, r].pack("C3") }.join.b + ("\x00" * (stride - w * 3)).b }
    rows = rows.reverse unless top_down
    data = rows.join.b
    header = "BM".b + [54 + data.bytesize, 0, 54].pack("VVV") +
             [40, w, top_down ? -h : h, 1, 24, 0, data.bytesize, 2835, 2835, 0, 0].pack("Vl<l<vvVVl<l<VV")
    L::Bmp.new(header + data)
  end

  def scene(bg, w: 5, h: 4)
    px = Array.new(h) { Array.new(w) { [bg, bg, bg] } }
    px[1][1] = [200, 100, 50]                         # opac
    px[2][3] = [(bg + 255) / 2, bg / 2, bg / 2]       # semitransparent rosu
    px
  end

  def test_bmp_orientation
    [false, true].each do |td|
      b = bmp(scene(0), top_down: td)
      assert_equal [5, 4], [b.width, b.height]
      assert_equal [50, 100, 200], b.pixel(1, 1)
      assert_equal [0, 0, 0], b.pixel(1, 2)
    end
  end

  def test_bbox_and_alpha
    black = bmp(scene(0))
    white = bmp(scene(255), top_down: true)
    box = L.object_bbox(black, white)
    assert_equal [1, 1, 3, 2], box
    rgba = L.compose_rgba(black, white, box)
    assert_equal 3 * 2 * 4, rgba.bytesize
    assert_equal [200, 100, 50, 255], rgba.byteslice(0, 4).unpack("C4")
    assert_equal [0, 0, 0, 0], rgba.byteslice(4, 4).unpack("C4")
    r, g, b, a = rgba.byteslice(12 + 8, 4).unpack("C4")
    assert_in_delta 128, a, 1
    assert_in_delta 255, r, 2
    assert_in_delta 0, g, 1
    assert_in_delta 0, b, 1
  end

  def test_bbox_empty
    assert_nil L.object_bbox(bmp(Array.new(3) { Array.new(3) { [0, 0, 0] } }),
                             bmp(Array.new(3) { Array.new(3) { [255, 255, 255] } }))
  end

  def test_black_object_on_black_row
    px = Array.new(2) { Array.new(3) { [0, 0, 0] } }
    pw = Array.new(2) { Array.new(3) { [255, 255, 255] } }
    pw[1][2] = [0, 0, 0] # obiect negru opac
    assert_equal [2, 1, 2, 1], L.object_bbox(bmp(px), bmp(pw))
  end

  def test_png_roundtrip
    rgba = [1, 2, 3, 4, 5, 6, 7, 8].pack("C*") * 2
    png = L.encode_png(2, 2, rgba)
    assert_equal "\x89PNG\r\n\x1A\n".b, png.byteslice(0, 8)
    assert_equal [2, 2, 8, 6], png.byteslice(16, 10).unpack("NNCC")
    idatLen = png.byteslice(33, 4).unpack1("N")
    assert_equal "IDAT", png.byteslice(37, 4)
    raw = Zlib::Inflate.inflate(png.byteslice(41, idatLen))
    assert_equal ("\x00".b + rgba.byteslice(0, 8)) * 2, raw
    assert png.end_with?(L.png_chunk("IEND", "".b))
  end

  def test_union_and_pad
    assert_equal [0, 1, 5, 9], L.union_box([2, 1, 5, 3], [0, 4, 3, 9])
    assert_equal [1, 2], L.union_box(nil, [1, 2])
    assert_equal [0, 0, 9, 6], L.pad_box([1, 1, 8, 5], 2, 10, 7)
  end

  def test_csv
    lines = L.csv_lines([{ tag: "P01", state: "run", file: "P01_run.png", x: 1, y: 2, w: 3, h: 4 }])
    assert_equal "P01;run;P01_run.png;1;2;3;4", lines[1]
  end
end
