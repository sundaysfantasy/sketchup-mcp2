require 'zlib'

# Logica fara SketchUp: nume, stari, cai, citire BMP, transparenta din doua
# randari (fundal negru / alb), scriere PNG. Testata in test/test_hmi_logic.rb.
module SCHmiExport
  module Logic
    OUTPUT_ROOT = "C:/Claude"
    CONFIG_PATH = "C:/Claude/HMI/hmi_export.json"

    # Setarile implicite; fisierul de configurare le suprascrie cheie cu cheie.
    # culoare null = materialele originale ale modelului.
    DEFAULT_CONFIG = {
      "scena" => "HMI",
      "latime" => 1536,
      "inaltime" => 864,
      "folder" => "C:/Claude/HMI/{model}",
      "prefix" => "HMI_",
      "fundal_transparent" => true,
      "margine_px" => 2,
      "stari" => {
        "P" => [
          { "nume" => "stop", "culoare" => nil },
          { "nume" => "run", "culoare" => "#2ecc40" },
          { "nume" => "fault", "culoare" => "#ff4136" },
        ],
        "implicit" => [
          { "nume" => "ok", "culoare" => nil },
          { "nume" => "alarm", "culoare" => "#ff4136" },
        ],
      },
    }.freeze

    COLOR_RE = /\A#[0-9a-fA-F]{6}\z/

    # Combina fisierul cu valorile implicite si verifica tot; intoarce [config, erori].
    def self.merge_config(user)
      user = {} unless user.is_a?(Hash)
      cfg = DEFAULT_CONFIG.merge(user)
      errors = []
      %w[latime inaltime].each do |k|
        errors << "#{k} trebuie sa fie intreg intre 64 si 8192" unless cfg[k].is_a?(Integer) && cfg[k].between?(64, 8192)
      end
      errors << "margine_px trebuie sa fie intreg intre 0 si 50" unless cfg["margine_px"].is_a?(Integer) && cfg["margine_px"].between?(0, 50)
      errors << "prefix trebuie sa fie text nevid, doar litere, cifre si _" unless cfg["prefix"].is_a?(String) && cfg["prefix"].match?(/\A[A-Za-z0-9_]+\z/)
      errors << "fundal_transparent trebuie sa fie true sau false" unless [true, false].include?(cfg["fundal_transparent"])
      errors << "scena trebuie sa fie text" unless cfg["scena"].is_a?(String)
      errors << "folder trebuie sa fie text" unless cfg["folder"].is_a?(String)
      stari = cfg["stari"]
      if !stari.is_a?(Hash) || !stari["implicit"].is_a?(Array)
        errors << "stari trebuie sa aiba cel putin lista \"implicit\""
      else
        stari.each do |tip, lista|
          unless lista.is_a?(Array) && !lista.empty?
            errors << "stari.#{tip}: lista goala sau gresita"
            next
          end
          nume = []
          lista.each do |st|
            n = st.is_a?(Hash) ? st["nume"] : nil
            c = st.is_a?(Hash) ? st["culoare"] : :lipsa
            errors << "stari.#{tip}: nume de stare gresit #{n.inspect}" unless n.is_a?(String) && n.match?(/\A[A-Za-z0-9_\-]+\z/)
            errors << "stari.#{tip}.#{n}: culoare gresita #{c.inspect} (#rrggbb sau null)" unless c.nil? || (c.is_a?(String) && c.match?(COLOR_RE))
            nume << n
          end
          errors << "stari.#{tip}: nume de stare duplicate" if nume.uniq.size != nume.size
        end
      end
      [cfg, errors]
    end

    # "HMI_P01" -> {tag: "P01", type: "P"}; orice alt nume -> nil.
    def self.parse_name(name, prefix = "HMI_")
      m = /\A#{Regexp.escape(prefix)}([A-Za-z]+)(\d*)\z/.match(name.to_s.strip)
      return nil unless m
      { tag: "#{m[1].upcase}#{m[2]}", type: m[1].upcase }
    end

    # [[nume, culoare|nil], ...] pentru tipul dat (cheia tipului fara majuscule).
    def self.states_for(type, stari = DEFAULT_CONFIG["stari"])
      key = stari.keys.find { |k| k.to_s.upcase == type.to_s.upcase } || "implicit"
      stari[key].map { |st| [st["nume"], st["culoare"]] }
    end

    def self.output_dir(pattern, model_title)
      pattern.to_s.gsub("{model}", safe_file_name(model_title.to_s.empty? ? "model" : model_title))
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

    # BMP necomprimat 24 / 32 biti. Randurile se adreseaza de sus in jos (y = 0 sus),
    # indiferent de ordinea din fisier.
    class Bmp
      attr_reader :width, :height, :bpp

      def initialize(bytes)
        bytes = bytes.b
        raise "Nu e fisier BMP" unless bytes.byteslice(0, 2) == "BM"
        offset = bytes.byteslice(10, 4).unpack1("V")
        @width = bytes.byteslice(18, 4).unpack1("l<")
        h = bytes.byteslice(22, 4).unpack1("l<")
        @bpp = bytes.byteslice(28, 2).unpack1("v") / 8
        compression = bytes.byteslice(30, 4).unpack1("V")
        raise "BMP cu #{@bpp * 8} biti nesuportat" unless [3, 4].include?(@bpp)
        raise "BMP comprimat nesuportat" unless [0, 3].include?(compression)
        @topDown = h < 0
        @height = h.abs
        @stride = ((@width * @bpp * 8 + 31) / 32) * 4
        @data = bytes.byteslice(offset, @stride * @height)
        raise "BMP trunchiat" if @data.nil? || @data.bytesize < @stride * @height
      end

      def row_offset(y)
        (@topDown ? y : @height - 1 - y) * @stride
      end

      # [b, g, r]
      def pixel(x, y)
        o = row_offset(y) + x * @bpp
        [@data.getbyte(o), @data.getbyte(o + 1), @data.getbyte(o + 2)]
      end

      def row_bytes(y)
        @data.byteslice(row_offset(y), @width * @bpp)
      end
    end

    def self.read_bmp(path)
      Bmp.new(File.binread(path))
    end

    # Pixel de fundal: negru pe randarea neagra si alb pe cea alba.
    def self.background?(black, white, x, y)
      black.pixel(x, y) == [0, 0, 0] && white.pixel(x, y) == [255, 255, 255]
    end

    # Cel mai mic dreptunghi [x0, y0, x1, y1] (inclusiv, y = 0 sus) cu pixeli
    # care nu sunt fundal, sau nil.
    def self.object_bbox(black, white)
      raise "Randari de marimi diferite" unless black.width == white.width && black.height == white.height
      w = black.width
      zeroRow = ("\x00" * (w * black.bpp)).b
      x0 = w
      x1 = -1
      y0 = nil
      y1 = nil
      black.height.times do |y|
        # Rand complet negru pe fundal negru: verificam si albul pixel cu pixel
        # doar unde e nevoie (randul negru poate fi negru si din obiect).
        blackEmpty = black.bpp == 3 && black.row_bytes(y) == zeroRow
        first = nil
        last = nil
        w.times do |x|
          next if blackEmpty && white.pixel(x, y) == [255, 255, 255]
          next if !blackEmpty && background?(black, white, x, y)
          first ||= x
          last = x
        end
        next unless first
        y0 ||= y
        y1 = y
        x0 = first if first < x0
        x1 = last if last > x1
      end
      return nil unless y0
      [x0, y0, x1, y1]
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

    # RGBA pe randuri, de sus in jos. Pe negru se vede a*C, pe alb a*C + (1-a)*255,
    # deci a = 1 - (alb - negru)/255 si C = negru / a.
    def self.compose_rgba(black, white, box)
      x0, y0, x1, y1 = box
      out = String.new(capacity: (x1 - x0 + 1) * (y1 - y0 + 1) * 4, encoding: Encoding::BINARY)
      (y0..y1).each do |y|
        (x0..x1).each do |x|
          bb, bg, br = black.pixel(x, y)
          wb, wg, wr = white.pixel(x, y)
          diff = ((wr - br) + (wg - bg) + (wb - bb)) / 3.0
          a = (255 - diff).round
          a = 0 if a < 0
          a = 255 if a > 255
          if a == 0
            out << "\x00\x00\x00\x00".b
          else
            out << [[br * 255 / a, 255].min, [bg * 255 / a, 255].min, [bb * 255 / a, 255].min, a].pack("C4")
          end
        end
      end
      out
    end

    def self.png_chunk(type, data)
      [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
    end

    # PNG RGBA 8 biti, fara filtre.
    def self.encode_png(width, height, rgba)
      raw = String.new(capacity: (width * 4 + 1) * height, encoding: Encoding::BINARY)
      rowBytes = width * 4
      height.times { |y| raw << "\x00".b << rgba.byteslice(y * rowBytes, rowBytes) }
      "\x89PNG\r\n\x1A\n".b +
        png_chunk("IHDR", [width, height, 8, 6, 0, 0, 0].pack("NNCCCCC")) +
        png_chunk("IDAT", Zlib::Deflate.deflate(raw, Zlib::BEST_COMPRESSION)) +
        png_chunk("IEND", "".b)
    end

    def self.csv_lines(rows)
      ["obiect;stare;fisier;x;y;latime;inaltime"] +
        rows.map { |r| [r[:tag], r[:state], r[:file], r[:x], r[:y], r[:w], r[:h]].join(";") }
    end
  end
end
