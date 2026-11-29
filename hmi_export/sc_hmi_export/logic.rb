# Logica fara SketchUp: nume, stari, cai, cautarea conturului in canalul alfa,
# decupare. Testata in test/test_hmi_logic.rb.
module SCHmiExport
  module Logic
    NAME_RE = /\AHMI_([A-Za-z]+)(\d*)\z/

    # Starile pe tip de obiect. Culoare nil = materialele originale ale modelului.
    STATES = {
      "P" => [["stop", nil], ["run", "#2ecc40"], ["fault", "#ff4136"]],
    }.freeze
    DEFAULT_STATES = [["ok", nil], ["alarm", "#ff4136"]].freeze

    OUTPUT_ROOT = "C:/Claude"

    # "HMI_P01" -> {tag: "P01", type: "P"}; orice alt nume -> nil.
    def self.parse_name(name)
      m = NAME_RE.match(name.to_s.strip)
      return nil unless m
      { tag: "#{m[1].upcase}#{m[2]}", type: m[1].upcase }
    end

    def self.states_for(type)
      STATES.fetch(type, DEFAULT_STATES)
    end

    def self.normalize_path(path)
      path.to_s.strip.tr("\\", "/").sub(%r{/+\z}, "")
    end

    # Iesirea e permisa doar sub C:\Claude (comparatie fara majuscule, fara "..").
    def self.allowed_output?(path, root = OUTPUT_ROOT)
      p = normalize_path(path)
      r = normalize_path(root)
      return false if p.empty? || p.split("/").include?("..")
      pd = p.downcase
      rd = r.downcase
      pd == rd || pd.start_with?(rd + "/")
    end

    def self.safe_file_name(name)
      name.to_s.gsub(/[^A-Za-z0-9_\-]/, "_")
    end

    # Cauta cel mai mic dreptunghi cu pixeli netransparenti.
    # data: sirul de octeti al imaginii, randuri in ordinea din sir.
    # Intoarce [x0, r0, x1, r1] (inclusiv, in coordonatele sirului) sau nil.
    def self.alpha_bbox(data, width, height, bytes_per_pixel, alpha_offset, row_stride)
      x0 = width
      x1 = -1
      r0 = nil
      r1 = nil
      height.times do |r|
        rowStart = r * row_stride
        first = nil
        last = nil
        width.times do |x|
          if data.getbyte(rowStart + x * bytes_per_pixel + alpha_offset) > 0
            first ||= x
            last = x
          end
        end
        next unless first
        r0 ||= r
        r1 = r
        x0 = first if first < x0
        x1 = last if last > x1
      end
      return nil unless r0
      [x0, r0, x1, r1]
    end

    def self.union_box(a, b)
      return b unless a
      return a unless b
      [[a[0], b[0]].min, [a[1], b[1]].min, [a[2], b[2]].max, [a[3], b[3]].max]
    end

    # Margine de cativa pixeli in jurul conturului, limitata la cadru.
    def self.pad_box(box, pad, width, height)
      [[box[0] - pad, 0].max, [box[1] - pad, 0].max,
       [box[2] + pad, width - 1].min, [box[3] + pad, height - 1].min]
    end

    # Decupeaza box din data; rezultatul e fara padding de rand.
    def self.crop_data(data, bytes_per_pixel, row_stride, box)
      x0, r0, x1, r1 = box
      rowBytes = (x1 - x0 + 1) * bytes_per_pixel
      out = String.new(capacity: rowBytes * (r1 - r0 + 1), encoding: Encoding::BINARY)
      (r0..r1).each do |r|
        out << data.byteslice(r * row_stride + x0 * bytes_per_pixel, rowBytes)
      end
      out
    end

    # Randul de sus al dreptunghiului in coordonate ecran (y = 0 sus).
    def self.top_y(box, height, bottom_up)
      bottom_up ? height - 1 - box[3] : box[1]
    end

    # Alege ordinea randurilor comparand pozitia verticala proiectata a
    # obiectului (fractie 0 = sus) cu centrul gasit in imagine.
    # Intoarce true / false, sau nil cand obiectul e prea aproape de mijloc.
    def self.guess_bottom_up(box, height, projected_center_frac)
      return nil if projected_center_frac.nil? || (projected_center_frac - 0.5).abs < 0.1
      rowFrac = ((box[1] + box[3]) / 2.0) / height
      (projected_center_frac - (1.0 - rowFrac)).abs < (projected_center_frac - rowFrac).abs
    end

    def self.csv_lines(rows)
      ["obiect;stare;fisier;x;y;latime;inaltime"] +
        rows.map { |r| [r[:tag], r[:state], r[:file], r[:x], r[:y], r[:w], r[:h]].join(";") }
    end
  end
end
