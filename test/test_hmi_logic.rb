require "minitest/autorun"
require "zlib"
require_relative "../hmi_export/sc_hmi_export/logic"

class TestHmiLogic < Minitest::Test
  L = SCHmiExport::Logic

  def test_suggest_type
    keys = %w[P MV SP* implicit]
    assert_equal "MV", L.suggest_type("2MV01", keys)
    assert_equal "SP*", L.suggest_type("1.3SPK", keys)
    assert_equal "P", L.suggest_type("HMI_P01", keys)
    assert_equal "implicit", L.suggest_type("1.1PIT01", keys)
    assert_equal "PIT", L.suggest_type("1.1pit01", %w[PIT P implicit])
    assert_equal "implicit", L.suggest_type("", keys)
  end

  def test_file_base
    assert_equal "1.1PIT01", L.file_base(" 1.1PIT01 ")
    assert_equal "2.1TH01-03", L.file_base("2.1TH01-03")
    assert_equal "1LS01_-_04", L.file_base("1LS01 - 04")
    assert_equal "Vana_s_t", L.file_base("Van\u0103 \u0219/\u021B")
    assert_equal "a.b", L.file_base("..a..b..")
    assert_equal "", L.file_base("...")
    assert_equal "1.1PIT01_alarm.png", L.state_file("1.1PIT01", "alarm")
    assert_equal "2MV01.png", L.state_file("2MV01", "")
  end

  def test_plan
    prev = { "obiecte" => { "A" => { "tip" => "P" }, "B" => { "tip" => "-" }, "D" => { "tip" => "P" } } }
    cur = { "A" => "P", "B" => "MV", "C" => "P" }
    p1 = L.plan("tot", prev, cur)
    assert_equal({ bg: true, render: %w[A B C], remove: %w[D], notes: [] }, p1)
    assert_equal({ bg: true, render: %w[A], remove: [], notes: [] }, L.plan("tot", nil, { "A" => "P" }))
    # selectie: lista schimbata -> refuz, cu numele
    e = assert_raises(RuntimeError) { L.plan("obiecte", prev, cur, %w[A]) }
    assert_includes e.message, "noi: C"
    assert_includes e.message, "scoase: D"
    assert_includes e.message, "Export complet"
    same = { "A" => "P", "B" => "-", "D" => "P" }
    assert_equal({ bg: false, render: %w[B], remove: [], notes: [] }, L.plan("obiecte", prev, same, %w[B]))
    # tip schimbat: refacut si daca nu e selectat
    retyped = { "A" => "P", "B" => "MV", "D" => "P" }
    p3 = L.plan("obiecte", prev, retyped, %w[A])
    assert_equal %w[A B], p3[:render]
    assert(p3[:notes].any? { |n| n.include?("B") })
    assert_raises(RuntimeError) { L.plan("obiecte", prev, same, []) }
    assert_raises(RuntimeError) { L.plan("obiecte", nil, same, %w[A]) }
  end

  def test_mark_state_and_migration
    assert_equal({ dinamic: false, tip: "implicit" }, L.mark_state({}))
    assert_equal({ dinamic: true, tip: "P3" }, L.mark_state({ "export" => true, "tip" => "P3" }))
    # export_bak are prioritate fata de export = false (cele 172 de obiecte v5/v3)
    assert_equal({ dinamic: true, tip: "P" }, L.mark_state({ "export_bak" => true, "export" => false, "tip" => "P" }))
    assert_equal({ dinamic: false, tip: "P" }, L.mark_state({ "export" => false, "tip" => "P" }))
    # formatul nou castiga
    assert_equal({ dinamic: false, tip: "P" }, L.mark_state({ "dinamic" => false, "export" => true, "tip" => "P" }))
    assert_nil L.migrate_marks({ "dinamic" => true, "tip" => "P" })
    assert_nil L.migrate_marks({})
    assert_equal({ dinamic: true, tip: "P", delete: %w[export export_bak] },
                 L.migrate_marks({ "export_bak" => true, "export" => false, "tip" => "P" }))
    assert_equal({ dinamic: true, tip: "implicit", delete: %w[export] }, L.migrate_marks({ "export" => true, "tip" => "implicit" }))
    assert_equal({ dinamic: false, tip: "P", delete: %w[export] }, L.migrate_marks({ "export" => false, "tip" => "P" }))
  end

  def test_layer_visibility_and_duplicates
    assert_equal true, L.layer_visible_in_page(false, false)
    assert_equal false, L.layer_visible_in_page(true, false)
    assert_equal false, L.layer_visible_in_page(false, true)
    assert_equal true, L.layer_visible_in_page(true, true)
    assert_equal %w[P1 p1], L.duplicate_names(%w[P1 V1 p1 X])
    assert_empty L.duplicate_names(%w[1.1SPZ01.P1 1.1SPZ01.P2])
  end

  def test_fingerprint
    cam = { eye: [0, 0, 1.00001], target: [1, 0, 0], up: [0, 0, 1], persp: true, fov: 35.0 }
    cfg = L::DEFAULT_CONFIG
    a = L.fingerprint(cfg, cam)
    b = L.fingerprint(cfg, cam.merge(eye: [0, 0, 1.0]))
    assert_empty L.fingerprint_diff(a, b)
    c = L.fingerprint(cfg.merge("latime" => 100), cam.merge(eye: [0, 0, 2]))
    assert_equal %w[camera latimea], L.fingerprint_diff(a, c)
    assert_equal 7, L.fingerprint_diff(nil, a).size
  end

  def test_states
    assert_equal %w[stop run fault], L.states_for("P").map(&:first)
    assert_equal %w[ok alarm], L.states_for("FT").map(&:first)
    stari = { "v" => [{ "nume" => "open", "culoare" => "#00ff00" }], "implicit" => [{ "nume" => "x", "culoare" => nil }] }
    assert_equal [["open", "#00ff00"]], L.states_for("V", stari)
    assert_equal [["x", nil]], L.states_for("P", stari)
  end

  def test_fara_stari_and_old_prefix_key
    assert_equal [["", nil]], L.states_for(L::FARA_STARI)
    cfg, errors = L.merge_config({ "prefix" => "HMI_" })
    assert_empty errors
    refute cfg.key?("prefix")
    _, errors = L.merge_config({ "stari" => { "implicit" => [{ "nume" => "ok", "culoare" => nil }], "-" => [{ "nume" => "a", "culoare" => nil }] } })
    assert_equal 1, errors.size
    _, errors = L.merge_config({ "stari" => { "implicit" => [{ "nume" => "ok", "culoare" => nil }], "SP*" => [{ "nume" => "a", "culoare" => nil }] } })
    assert_empty errors
  end

  def test_config_defaults_and_override
    cfg, errors = L.merge_config({ "latime" => 1200 })
    assert_empty errors
    assert_equal 1200, cfg["latime"]
    assert_equal 864, cfg["inaltime"]
    assert_equal true, cfg["fundal_transparent"]
    assert_equal 2, cfg["supersampling"]
    _, errors = L.merge_config({ "supersampling" => 4, "latime" => 4000 })
    assert_equal 1, errors.size
  end

  def test_config_errors
    _, errors = L.merge_config({ "latime" => "mare", "fundal_transparent" => "da",
                                 "stari" => { "implicit" => [{ "nume" => "ok", "culoare" => "rosu" }, { "nume" => "ok", "culoare" => nil }] } })
    assert_equal 4, errors.size, errors.inspect
    _, errors = L.merge_config({ "stari" => { "P" => [] } })
    assert_equal 1, errors.size
  end

  def test_stari_rows_roundtrip
    rows = L.stari_to_rows(L::DEFAULT_CONFIG["stari"])
    assert_equal 5, rows.size
    assert_equal({ "tip" => "P", "nume" => "run", "culoare" => "#2ecc40" }, rows[1])
    assert_equal L::DEFAULT_CONFIG["stari"], L.rows_to_stari(rows)
    back = L.rows_to_stari([{ "tip" => " v ", "nume" => "open", "culoare" => "" }, { "tip" => "Implicit", "nume" => "ok", "culoare" => nil }])
    assert_equal({ "V" => [{ "nume" => "open", "culoare" => nil }], "implicit" => [{ "nume" => "ok", "culoare" => nil }] }, back)
  end

  def test_stil_must_be_text
    _, errors = L.merge_config({ "stil" => nil })
    assert_equal 1, errors.size
  end

  def test_default_config_is_valid_json_roundtrip
    require "json"
    cfg, errors = L.merge_config(JSON.parse(JSON.generate(L::DEFAULT_CONFIG)))
    assert_empty errors
    assert_equal "C:/Claude/HMI/parlament_v2/HMI_v4c", L.output_dir(cfg["folder"], "parlament_v2", "HMI_v4c")
    assert_equal "C:/Claude/HMI/model/scena", L.output_dir(cfg["folder"], "", "")
    assert_equal "C:/Claude/HMI/x", L.output_dir("C:/Claude/HMI/{model}", "x", "HMI")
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

  # Stil line-art (RenderMode 5): suprafetele au culoarea fixa din stil, deci
  # sunt la fel pe negru si pe alb -> opace; muchiile netezite peste fundal
  # dau opacitate partiala cu culoarea reala a liniei.
  def test_monochrome_lineart_alpha
    face = [24, 38, 70]
    cyan = [0, 200, 230]
    mix = ->(a, b) { a.zip(b).map { |x, y| (x + y) / 2 } }
    render = lambda do |bg|
      b = [bg, bg, bg]
      [[b, b, b, b],
       [b, face, face, mix.call(cyan, b)],   # suprafata, suprafata, contur netezit peste fundal
       [b, cyan, mix.call(cyan, face), b]]   # linie opaca, linie netezita peste suprafata
    end
    black = bmp(render.call(0))
    white = bmp(render.call(255))
    box = L.object_bbox(black, white)
    assert_equal [1, 1, 3, 2], box
    rgba = L.compose_rgba(black, white, box)
    px = ->(x, y) { rgba.byteslice(((y - 1) * 3 + (x - 1)) * 4, 4).unpack("C4") }
    assert_equal face + [255], px.call(1, 1)
    assert_equal face + [255], px.call(2, 1)
    assert_equal cyan + [255], px.call(1, 2)
    assert_equal mix.call(cyan, face) + [255], px.call(2, 2)
    r, g, b, a = px.call(3, 1)
    assert_in_delta 128, a, 1
    assert_in_delta 0, r, 1
    assert_in_delta 200, g, 2
    assert_in_delta 230, b, 2
    assert_equal 0, px.call(3, 2)[3]
  end

  # Cadrul mare 4x2 (s = 2) -> doi pixeli mici. Blocul stang: 1 din 4 pixeli
  # mari difera; blocul drept: toti.
  def test_coverage_fractional
    base = Array.new(2) { Array.new(4) { [10, 20, 30] } }
    obj = base.map(&:dup)
    obj[0][0] = [255, 0, 255]
    [[0, 2], [0, 3], [1, 2], [1, 3]].each { |y, x| obj[y][x] = [200, 0, 200] }
    cov = L.coverage(bmp(obj), bmp(base), [0, 0, 1, 0], 2)
    assert_equal [64, 255], cov.unpack("C*")
    noise = base.map(&:dup)
    noise[1][1] = [12, 21, 31] # sub prag
    assert_equal [0, 0], L.coverage(bmp(noise), bmp(base), [0, 0, 1, 0], 2).unpack("C*")
  end

  def test_apply_coverage
    rgba = [10, 20, 30, 255, 40, 50, 60, 128, 1, 2, 3, 255].pack("C*")
    out = L.apply_coverage(rgba, [255, 128, 0].pack("C*"))
    assert_equal [10, 20, 30, 255, 40, 50, 60, 64, 0, 0, 0, 0], out.unpack("C*")
    assert_raises(RuntimeError) { L.apply_coverage(rgba, [1].pack("C")) }
  end

  def test_layer_order_and_depth
    assert_in_delta 5.0, L.view_depth([0, 0, 0], [2, 0, 0], [5, 7, 1]), 1e-9
    assert_in_delta 0.0, L.view_depth([0, 0, 0], [0, 0, 0], [0, 0, 0]), 1e-9
    assert_equal({ "B" => 1, "A" => 2, "C" => 3 }, L.layer_order({ "A" => 10, "B" => 20, "C" => 1 }))
    assert_equal({ "A" => 1, "B" => 2 }, L.layer_order({ "B" => 5, "A" => 5 }))
  end

  def test_occlusion_setting_and_fingerprint
    cfg, errors = L.merge_config({})
    assert_empty errors
    assert_equal true, cfg["taie_acoperite"]
    _, errors = L.merge_config({ "taie_acoperite" => "da" })
    assert_equal 1, errors.size
    cam = { eye: [0, 0, 1], target: [1, 0, 0], up: [0, 0, 1], persp: true, fov: 35.0 }
    a = L.fingerprint(cfg, cam)
    b = L.fingerprint(cfg.merge("taie_acoperite" => false), cam)
    assert_equal ["taierea partilor acoperite"], L.fingerprint_diff(a, b)
  end

  def test_coloring_mode_setting
    cfg, errors = L.merge_config({})
    assert_empty errors
    assert_equal "suprafete", cfg["colorare_stari"]
    cfg, errors = L.merge_config({ "colorare_stari" => "linii" })
    assert_empty errors
    assert_equal "linii", cfg["colorare_stari"]
    _, errors = L.merge_config({ "colorare_stari" => "muchii" })
    assert_equal 1, errors.size
    assert_equal({}, L.line_state_ro(nil))
    assert_equal({ "EdgeColorMode" => 1, "ForegroundColor" => "#2ecc40" }, L.line_state_ro("#2ecc40"))
  end

  def test_fingerprint_includes_coloring_mode
    cam = { eye: [0, 0, 1], target: [1, 0, 0], up: [0, 0, 1], persp: true, fov: 35.0 }
    a = L.fingerprint(L::DEFAULT_CONFIG, cam)
    b = L.fingerprint(L::DEFAULT_CONFIG.merge("colorare_stari" => "linii"), cam)
    assert_equal ["colorarea starilor"], L.fingerprint_diff(a, b)
    old = a.reject { |k, _| k == "colorare_stari" } # manifest din 0.6.0
    assert_equal ["colorarea starilor"], L.fingerprint_diff(old, a)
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

  def test_align_box
    assert_equal [2, 0, 5, 3], L.align_box([3, 1, 4, 2], 2, 8, 8)
    assert_equal [0, 0, 7, 7], L.align_box([1, 1, 7, 7], 2, 8, 8)
  end

  def test_downsample
    # 4x2 pe negru: blocul stang 2x2 are un pixel alb si trei negri
    px = [[[255, 255, 255], [0, 0, 0], [10, 20, 30], [10, 20, 30]],
          [[0, 0, 0], [0, 0, 0], [10, 20, 30], [10, 20, 30]]]
    r = L.downsample(bmp(px), [0, 0, 3, 1], 2, [0, 0, 0])
    assert_equal [2, 1], [r.width, r.height]
    assert_equal [64, 64, 64], r.pixel(0, 0)
    assert_equal [30, 20, 10], r.pixel(1, 0) # BGR
    assert_equal [0, 0, 0], r.pixel(5, 5)    # in afara -> fundal
  end

  def test_supersampled_object_matches_alpha
    # obiect gri opac 2x2 la (2,2) intr-un cadru 6x6, randat la 2x -> 1 pixel la (1,1)
    mk = lambda do |bg|
      Array.new(6) { |y| Array.new(6) { |x| (2..3).cover?(x) && (2..3).cover?(y) ? [100, 100, 100] : [bg, bg, bg] } }
    end
    black = bmp(mk.call(0))
    white = bmp(mk.call(255))
    hi = L.align_box(L.object_bbox(black, white), 2, 6, 6)
    assert_equal [2, 2, 3, 3], hi
    rb = L.downsample(black, hi, 2, [0, 0, 0])
    rw = L.downsample(white, hi, 2, [255, 255, 255])
    rgba = L.compose_rgba(rb, rw, [1, 1, 1, 1])
    assert_equal [100, 100, 100, 255], rgba.unpack("C4")
    # in afara rasterului -> transparent
    assert_equal [0, 0, 0, 0], L.compose_rgba(rb, rw, [0, 0, 0, 0]).unpack("C4")
  end

  def test_bbox_speed_full_frame
    w = 3072
    h = 1728
    black = bmp_raw(w, h, 0)
    white = bmp_raw(w, h, 255)
    t = Time.now
    assert_nil L.object_bbox(black, white)
    assert_operator Time.now - t, :<, 2.0
  end

  def bmp_raw(w, h, v)
    data = (v.chr * (w * 3 * h)).b
    header = "BM".b + [54 + data.bytesize, 0, 54].pack("VVV") +
             [40, w, h, 1, 24, 0, data.bytesize, 0, 0, 0, 0].pack("Vl<l<vvVVl<l<VV")
    L::Bmp.new(header + data)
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
    lines = L.csv_lines([{ "obiect" => "1.1PIT01", "stare" => "run", "fisier" => "1.1PIT01_run.png", "x" => 1, "y" => 2, "latime" => 3, "inaltime" => 4 },
                         { "obiect" => "a;b", "stare" => "", "fisier" => "a_b.png", "x" => 0, "y" => 0, "latime" => 1, "inaltime" => 1 }])
    assert_equal "obiect;stare;fisier;x;y;latime;inaltime;ordine", lines[0]
    assert_equal "1.1PIT01;run;1.1PIT01_run.png;1;2;3;4;", lines[1]
    assert_equal "a_b;;a_b.png;0;0;1;1;", lines[2]
  end
end
