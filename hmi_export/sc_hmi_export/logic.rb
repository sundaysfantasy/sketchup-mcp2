require 'zlib'

# Logica fara SketchUp: nume, stari, cai, citire BMP, transparenta din doua
# randari (fundal negru / alb), scriere PNG. Testata in test/test_hmi_logic.rb.
module SCHmiExport
  module Logic
    OUTPUT_ROOT = "C:/Claude"
    CONFIG_PATH = "C:/Claude/HMI/hmi_export.json"
    # Lista obiectelor de exportat se tine in model, ca atribute pe instante.
    ATTR_DICT = "SC_HMI"
    # Tip special: o singura imagine, culorile din model.
    FARA_STARI = "-"
    # Starea exportului (amprenta cadrului, obiecte, fisiere), in folderul de iesire.
    MANIFEST = "export_hmi.json"

    # Setarile implicite; fisierul de configurare le suprascrie cheie cu cheie.
    # culoare null = materialele originale ale modelului.
    DEFAULT_CONFIG = {
      "scena" => "HMI",
      "latime" => 1536,
      "inaltime" => 864,
      "folder" => "C:/Claude/HMI/{model}/{scena}",
      "fundal_transparent" => true,
      "margine_px" => 2,
      "supersampling" => 2,
      "stil" => "",
      # "suprafete" = recolorare materiale; "linii" = culoarea liniilor
      # (pentru stiluri line-art, unde materialele nu se vad).
      "colorare_stari" => "suprafete",
      # Partile unui obiect acoperite de geometrie statica (din fundal) devin
      # transparente, ca obiectul sa ramana "in spate" in HMI.
      "taie_acoperite" => true,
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
    COLORING_MODES = %w[suprafete linii].freeze
    TYPE_RE = /\A[A-Za-z0-9_*?]+\z/

    # Combina fisierul cu valorile implicite si verifica tot; intoarce [config, erori].
    def self.merge_config(user)
      user = {} unless user.is_a?(Hash)
      # Cheile necunoscute (ex. "prefix" din versiunile vechi) se ignora.
      cfg = DEFAULT_CONFIG.merge(user.select { |k, _| DEFAULT_CONFIG.key?(k) })
      errors = []
      %w[latime inaltime].each do |k|
        errors << "#{k} trebuie sa fie intreg intre 64 si 8192" unless cfg[k].is_a?(Integer) && cfg[k].between?(64, 8192)
      end
      errors << "margine_px trebuie sa fie intreg intre 0 si 50" unless cfg["margine_px"].is_a?(Integer) && cfg["margine_px"].between?(0, 50)
      errors << "supersampling trebuie sa fie 1, 2, 3 sau 4" unless [1, 2, 3, 4].include?(cfg["supersampling"])
      if cfg["latime"].is_a?(Integer) && cfg["inaltime"].is_a?(Integer) && cfg["supersampling"].is_a?(Integer) &&
         [cfg["latime"], cfg["inaltime"]].max * cfg["supersampling"] > 8192
        errors << "latime/inaltime x supersampling depaseste 8192 px"
      end
      errors << "fundal_transparent trebuie sa fie true sau false" unless [true, false].include?(cfg["fundal_transparent"])
      errors << "scena trebuie sa fie text" unless cfg["scena"].is_a?(String)
      errors << "stil trebuie sa fie text (gol = stilul curent)" unless cfg["stil"].is_a?(String)
      errors << "folder trebuie sa fie text" unless cfg["folder"].is_a?(String)
      errors << "taie_acoperite trebuie sa fie true/false" unless [true, false].include?(cfg["taie_acoperite"])
      errors << "colorare_stari trebuie sa fie \"suprafete\" sau \"linii\"" unless COLORING_MODES.include?(cfg["colorare_stari"])
      stari = cfg["stari"]
      if !stari.is_a?(Hash) || !stari["implicit"].is_a?(Array)
        errors << "stari trebuie sa aiba cel putin lista \"implicit\""
      else
        stari.each do |tip, lista|
          unless tip == "implicit" || tip.to_s.match?(TYPE_RE)
            errors << "tip de obiect gresit #{tip.inspect}: doar litere, cifre, _ si * ? ca wildcard"
            next
          end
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

    # Tipul propus pentru un obiect dupa nume: primul grup de litere care are
    # rand in tabelul de stari (exact, apoi cu wildcard), altfel "implicit".
    # "1.1PIT01" -> "PIT"; "2MV01" -> "MV"; "1.3SPK" -> "SP*" daca exista.
    def self.suggest_type(name, keys)
      keys = keys.map(&:to_s).reject { |k| k == "implicit" }
      runs = name.to_s.scan(/[A-Za-z]+/).map(&:upcase)
      runs.each do |r|
        k = keys.find { |x| x.casecmp(r).zero? }
        return k if k
      end
      runs.each do |r|
        k = keys.find { |x| x.match?(/[*?]/) && wild_match?(x, r) }
        return k if k
      end
      "implicit"
    end

    # Optiunile de randare pentru o stare in modul "linii": culoare unica pe
    # muchii, culoarea starii. Culoare null -> nimic schimbat (liniile din stil).
    # Intoarce un Hash cheie -> valoare (culoarea ca "#rrggbb").
    def self.line_state_ro(color)
      return {} if color.nil?
      { "EdgeColorMode" => 1, "ForegroundColor" => color }
    end

    def self.wild_match?(pattern, text)
      re = Regexp.escape(pattern.to_s).gsub("\\*", ".*").gsub("\\?", ".")
      Regexp.new("\\A#{re}\\z", Regexp::IGNORECASE).match?(text.to_s)
    end

    # [[nume, culoare|nil], ...] pentru tipul ales. FARA_STARI -> o singura
    # imagine fara sufix ([["", nil]]); tip necunoscut -> "implicit".
    def self.states_for(type, stari = DEFAULT_CONFIG["stari"])
      return [["", nil]] if type == FARA_STARI
      key = stari.keys.find { |k| k.to_s.casecmp(type.to_s).zero? } || "implicit"
      stari[key].map { |st| [st["nume"], st["culoare"]] }
    end

    # Numele obiectului ca nume de fisier: fara diacritice; ce nu e litera,
    # cifra, punct, _ sau - devine _. "1.1PIT01" ramane "1.1PIT01".
    def self.file_base(name)
      s = name.to_s.strip.unicode_normalize(:nfd).gsub(/\p{Mn}/, "")
      s.gsub(/[^A-Za-z0-9_.\-]/, "_").gsub(/\.{2,}/, ".").sub(/\A\.+/, "").sub(/\.+\z/, "")
    end

    def self.state_file(base, state)
      state.to_s.empty? ? "#{base}.png" : "#{base}_#{safe_file_name(state)}.png"
    end

    # Ce determina pozitiile: daca difera, exportul partial nu mai e aliniat.
    FINGERPRINT_LABELS = { "camera" => "camera", "latime" => "latimea", "inaltime" => "inaltimea",
                           "supersampling" => "supersampling", "stil" => "stilul",
                           "colorare_stari" => "colorarea starilor",
                           "taie_acoperite" => "taierea partilor acoperite" }.freeze

    def self.fingerprint(cfg, cam)
      cam_vals = [cam[:eye], cam[:target], cam[:up]].flat_map { |p| p.to_a.map { |v| v.to_f.round(3) } } +
                 [cam[:persp] ? 1 : 0, cam[:persp] ? cam[:fov].to_f.round(3) : cam[:height].to_f.round(3)]
      { "camera" => cam_vals, "latime" => cfg["latime"], "inaltime" => cfg["inaltime"],
        "supersampling" => cfg["supersampling"], "stil" => cfg["stil"], "colorare_stari" => cfg["colorare_stari"],
        "taie_acoperite" => cfg["taie_acoperite"] }
    end

    def self.fingerprint_diff(old, new)
      FINGERPRINT_LABELS.keys.reject { |k| old.is_a?(Hash) && old[k] == new[k] }.map { |k| FINGERPRINT_LABELS[k] }
    end

    # Ce face un export. mode: "tot" | "obiecte" | "fundal".
    # prev = manifestul anterior (sau nil), current = {nume => tip} in ordinea
    # listei, refa = numele alese pentru refacere.
    # Intoarce {bg:, render: [nume], remove: [nume], notes: [text]}.
    def self.plan(mode, prev, current, refa = [])
      names = current.keys
      if mode == "tot"
        old = prev ? prev["obiecte"].keys : []
        return { bg: true, render: names, remove: old - names, notes: [] }
      end
      raise "Nu exista export anterior pentru aceasta scena; fa intai Export complet." unless prev
      old = prev["obiecte"]
      added = names - old.keys
      removed = old.keys - names
      unless (added + removed).empty?
        msg = ["Lista obiectelor dinamice din scena s-a schimbat fata de ultimul export:"]
        msg << "noi: #{added.join(', ')}" unless added.empty?
        msg << "scoase: #{removed.join(', ')}" unless removed.empty?
        msg << "Fa Export complet (fundalul trebuie refacut)."
        raise msg.join("\n")
      end
      changed = names.select { |n| old[n]["tip"] != current[n] }
      notes = []
      notes << "Tip de stari schimbat, refacute si ele: #{(changed - refa).join(', ')}" unless (changed - refa).empty?
      render = names & (refa | changed)
      raise "Selectia nu contine obiecte dinamice din scena." if render.empty?
      { bg: false, render: render, remove: [], notes: notes }
    end

    # Starea de marcare a unui obiect din atributele lui (dictionar SC_HMI).
    # "dinamic" (true/false) e formatul 0.9; fara el se citesc atributele vechi:
    # export_bak = true -> dinamic (inainte de export, care e false pe acelea),
    # export = true -> dinamic, altfel static.
    def self.mark_state(attrs)
      tip = attrs["tip"].to_s.empty? ? "implicit" : attrs["tip"].to_s
      dyn = if [true, false].include?(attrs["dinamic"]) then attrs["dinamic"]
            elsif attrs["export_bak"] == true then true
            elsif attrs["export"] == true then true
            else false
            end
      { dinamic: dyn, tip: tip }
    end

    LEGACY_KEYS = %w[export export_bak].freeze

    # Conversia la formatul 0.9: nil daca nu e nimic de schimbat, altfel
    # {dinamic:, tip:, delete: [chei vechi de sters]}.
    def self.migrate_marks(attrs)
      legacy = LEGACY_KEYS.select { |k| attrs.key?(k) }
      return nil if legacy.empty?
      st = mark_state(attrs)
      { dinamic: st[:dinamic], tip: st[:tip], delete: legacy }
    end

    # Vizibilitatea unui tag intr-o scena: Page#layers da tag-urile care NU au
    # vizibilitatea implicita in scena; implicit = ascuns daca are
    # LAYER_HIDDEN_BY_DEFAULT, altfel vizibil.
    def self.layer_visible_in_page(listed, hidden_by_default)
      listed ? hidden_by_default : !hidden_by_default
    end

    # Numele care apar de mai multe ori (dupa numele de fisier, fara majuscule).
    def self.duplicate_names(names)
      names.group_by { |n| file_base(n).downcase }.values.select { |g| g.size > 1 }.flatten.uniq
    end

    # Pentru tabelul din fereastra: stari -> randuri [{tip, nume, culoare}] si inapoi.
    def self.stari_to_rows(stari)
      stari.flat_map { |tip, lista| lista.map { |st| { "tip" => tip, "nume" => st["nume"], "culoare" => st["culoare"] } } }
    end

    def self.rows_to_stari(rows)
      out = {}
      rows.each do |r|
        tip = r["tip"].to_s.strip
        tip = tip.upcase unless tip.casecmp("implicit").zero?
        tip = "implicit" if tip.casecmp("implicit").zero?
        c = r["culoare"]
        c = nil if c.is_a?(String) && c.strip.empty?
        (out[tip] ||= []) << { "nume" => r["nume"].to_s.strip, "culoare" => c }
      end
      out
    end

    def self.output_dir(pattern, model_title, scene = "")
      pattern.to_s.gsub("{model}", safe_file_name(model_title.to_s.empty? ? "model" : model_title))
             .gsub("{scena}", safe_file_name(scene.to_s.empty? ? "scena" : scene))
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

      # Octetii pixelilor x0..x1 (inclusiv) de pe randul y.
      def row_slice(y, x0, x1)
        @data.byteslice(row_offset(y) + x0 * @bpp, (x1 - x0 + 1) * @bpp)
      end
    end

    # Imagine BGR in memorie, de sus in jos, asezata la (ox, oy) intr-un cadru mai
    # mare; in afara ei pixel() intoarce culoarea de fundal data.
    class Raster
      attr_reader :ox, :oy, :width, :height

      def initialize(ox, oy, width, height, data, outside)
        @ox = ox
        @oy = oy
        @width = width
        @height = height
        @data = data
        @outside = outside
      end

      def pixel(x, y)
        lx = x - @ox
        ly = y - @oy
        return @outside if lx < 0 || ly < 0 || lx >= @width || ly >= @height
        o = (ly * @width + lx) * 3
        [@data.getbyte(o), @data.getbyte(o + 1), @data.getbyte(o + 2)]
      end
    end

    # Media pe blocuri s x s din bmp, pentru dreptunghiul box (coordonate mari,
    # aliniat la s). Rezultatul e la rezolutia mica, asezat la box / s.
    def self.downsample(bmp, box, s, outside)
      x0, y0, x1, y1 = box
      bpp = bmp.bpp
      lw = (x1 - x0 + 1) / s
      lh = (y1 - y0 + 1) / s
      n = s * s
      half = n / 2
      out = String.new(capacity: lw * lh * 3, encoding: Encoding::BINARY)
      lh.times do |ly|
        sums = Array.new(lw * 3, 0)
        s.times do |dy|
          vals = bmp.row_slice(y0 + ly * s + dy, x0, x1).unpack("C*")
          lw.times do |lx|
            base = lx * s * bpp
            j = lx * 3
            s.times do |dx|
              o = base + dx * bpp
              sums[j] += vals[o]
              sums[j + 1] += vals[o + 1]
              sums[j + 2] += vals[o + 2]
            end
          end
        end
        out << sums.map { |v| (v + half) / n }.pack("C*")
      end
      Raster.new(x0 / s, y0 / s, lw, lh, out, outside)
    end

    # Extinde box la multipli de s, in limitele cadrului mare (latime/inaltime multipli de s).
    def self.align_box(box, s, width, height)
      [(box[0] / s) * s, (box[1] / s) * s,
       [((box[2] / s) + 1) * s - 1, width - 1].min, [((box[3] / s) + 1) * s - 1, height - 1].min]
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
    # Primul pixel (de la stanga) unde randul nu e fundal; nil daca tot randul e fundal.
    # Cautare binara pe prefixe: comparatia de siruri e facuta in C, deci rapida.
    def self.first_object_px(rb, rw, zeroRow, ffRow, bpp, w)
      return nil if rb == zeroRow && rw == ffRow
      lo = 0
      hi = w - 1
      while lo < hi
        mid = (lo + hi) / 2
        n = (mid + 1) * bpp
        if rb.byteslice(0, n) == zeroRow.byteslice(0, n) && rw.byteslice(0, n) == ffRow.byteslice(0, n)
          lo = mid + 1
        else
          hi = mid
        end
      end
      lo
    end

    def self.last_object_px(rb, rw, zeroRow, ffRow, bpp, w)
      lo = 0
      hi = w - 1
      while lo < hi
        mid = (lo + hi + 1) / 2
        o = mid * bpp
        n = (w - mid) * bpp
        if rb.byteslice(o, n) == zeroRow.byteslice(o, n) && rw.byteslice(o, n) == ffRow.byteslice(o, n)
          hi = mid - 1
        else
          lo = mid
        end
      end
      lo
    end

    # Cel mai mic dreptunghi [x0, y0, x1, y1] (inclusiv, y = 0 sus) cu pixeli
    # care nu sunt fundal (negru pe randarea neagra si alb pe cea alba), sau nil.
    def self.object_bbox(black, white)
      raise "Randari de marimi diferite" unless black.width == white.width && black.height == white.height
      raise "Randarile trebuie sa fie BMP 24 biti" unless black.bpp == 3 && white.bpp == 3
      w = black.width
      zeroRow = ("\x00" * (w * 3)).b
      ffRow = ("\xFF" * (w * 3)).b
      x0 = w
      x1 = -1
      y0 = nil
      y1 = nil
      black.height.times do |y|
        rb = black.row_bytes(y)
        rw = white.row_bytes(y)
        first = first_object_px(rb, rw, zeroRow, ffRow, 3, w)
        next unless first
        last = last_object_px(rb, rw, zeroRow, ffRow, 3, w)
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

    # Diferenta minima (suma pe canale) intre randarea cu obiect si cea fara,
    # ca pixelul sa fie socotit "obiect vizibil".
    MASK_TOLERANCE = 6

    # Acoperirea vizibila a obiectului, la rezolutia mica, pe dreptunghiul box
    # (coordonate mici): 0 = acoperit complet de geometrie statica, 255 = vizibil.
    # with_obj = randarea cu obiectul (culoare unica) si geometria statica,
    # without = aceeasi randare fara obiect; amandoua la rezolutia mare (x s).
    # Un pixel mic e media celor s x s pixeli mari, deci taietura are margini fine.
    def self.coverage(with_obj, without, box, s)
      raise "Randari de marimi diferite" unless with_obj.width == without.width && with_obj.height == without.height
      x0, y0, x1, y1 = box
      lw = x1 - x0 + 1
      n = s * s
      bpp = with_obj.bpp
      out = String.new(capacity: lw * (y1 - y0 + 1), encoding: Encoding::BINARY)
      (y0..y1).each do |ly|
        counts = Array.new(lw, 0)
        s.times do |dy|
          y = ly * s + dy
          a = with_obj.row_slice(y, x0 * s, (x1 + 1) * s - 1)
          b = without.row_slice(y, x0 * s, (x1 + 1) * s - 1)
          next if a == b
          av = a.unpack("C*")
          bv = b.unpack("C*")
          (lw * s).times do |i|
            o = i * bpp
            d = (av[o] - bv[o]).abs + (av[o + 1] - bv[o + 1]).abs + (av[o + 2] - bv[o + 2]).abs
            counts[i / s] += 1 if d > MASK_TOLERANCE
          end
        end
        out << counts.map { |c| (c * 255 + n / 2) / n }.pack("C*")
      end
      out
    end

    # Inmulteste alfa din rgba cu acoperirea (un octet pe pixel, aceeasi ordine).
    def self.apply_coverage(rgba, cov)
      raise "Masca de alta marime" unless cov.bytesize * 4 == rgba.bytesize
      out = rgba.dup
      cov.bytesize.times do |i|
        c = cov.getbyte(i)
        next if c == 255
        o = i * 4 + 3
        a = (out.getbyte(o) * c + 127) / 255
        if a.zero?
          out.setbyte(o - 3, 0)
          out.setbyte(o - 2, 0)
          out.setbyte(o - 1, 0)
        end
        out.setbyte(o, a)
      end
      out
    end

    # Ordinea de asezare in HMI: 1 = cel mai departe de camera (se pune primul,
    # dedesubt). depths = {nume => distanta pe directia de privire}.
    def self.layer_order(depths)
      depths.sort_by { |n, d| [-d, n] }.each_with_index.map { |(n, _), i| [n, i + 1] }.to_h
    end

    # Distanta lui p fata de ochi, pe directia de privire (merge si la paralel).
    def self.view_depth(eye, target, p)
      e = eye.to_a.map(&:to_f)
      d = target.to_a.map(&:to_f).zip(e).map { |a, b| a - b }
      len = Math.sqrt(d.sum { |v| v * v })
      len = 1.0 if len.zero?
      p.to_a.map(&:to_f).zip(e).each_with_index.sum { |(a, b), i| (a - b) * d[i] / len }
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
      ["obiect;stare;fisier;x;y;latime;inaltime;ordine"] +
        rows.map { |r| [r["obiect"].to_s.tr(";", "_"), r["stare"], r["fisier"], r["x"], r["y"], r["latime"], r["inaltime"], r["ordine"]].join(";") }
    end
  end
end
