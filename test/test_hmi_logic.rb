require "minitest/autorun"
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
  end

  def test_allowed_output
    assert L.allowed_output?("C:\\Claude\\HMI\\parlament")
    assert L.allowed_output?("c:/claude")
    refute L.allowed_output?("C:\\Claude2\\x")
    refute L.allowed_output?("C:\\Claude\\..\\Windows")
    refute L.allowed_output?("D:\\HMI")
    refute L.allowed_output?("")
  end

  # Imagine 6x4 BGRA cu padding 2 octeti pe rand; pixeli vizibili la (1,1) si (3,2).
  def make_image
    w = 6
    h = 4
    stride = w * 4 + 2
    data = ("\x00".b * (stride * h))
    [[1, 1], [3, 2]].each { |x, r| data.setbyte(r * stride + x * 4 + 3, 255); data.setbyte(r * stride + x * 4, 7) }
    [data, w, h, stride]
  end

  def test_alpha_bbox_and_crop
    data, w, h, stride = make_image
    box = L.alpha_bbox(data, w, h, 4, 3, stride)
    assert_equal [1, 1, 3, 2], box
    crop = L.crop_data(data, 4, stride, box)
    assert_equal 3 * 4 * 2, crop.bytesize
    assert_equal 255, crop.getbyte(3)          # (1,1) -> primul pixel
    assert_equal 255, crop.getbyte(12 + 8 + 3) # (3,2) -> rand 2, coloana 3
    assert_equal 7, crop.getbyte(12 + 8)
  end

  def test_alpha_bbox_empty
    assert_nil L.alpha_bbox("\x00".b * 64, 4, 4, 4, 3, 16)
  end

  def test_union_and_pad
    assert_equal [0, 1, 5, 9], L.union_box([2, 1, 5, 3], [0, 4, 3, 9])
    assert_equal [1, 2], L.union_box(nil, [1, 2])
    assert_equal [0, 0, 9, 6], L.pad_box([1, 1, 8, 5], 2, 10, 7)
  end

  def test_top_y_and_orientation
    box = [0, 10, 5, 19] # randurile 10..19 dintr-o imagine de 100
    assert_equal 10, L.top_y(box, 100, false)
    assert_equal 80, L.top_y(box, 100, true)
    # obiect proiectat sus (0.15): imaginea il are la randurile 10..19 -> de sus in jos
    assert_equal false, L.guess_bottom_up(box, 100, 0.15)
    # obiect proiectat jos (0.85) -> sirul e de jos in sus
    assert_equal true, L.guess_bottom_up(box, 100, 0.85)
    assert_nil L.guess_bottom_up(box, 100, 0.55)
  end

  def test_csv
    lines = L.csv_lines([{ tag: "P01", state: "run", file: "P01_run.png", x: 1, y: 2, w: 3, h: 4 }])
    assert_equal "P01;run;P01_run.png;1;2;3;4", lines[1]
  end
end
