require 'fileutils'
require_relative 'logic'

module SCHmiExport
  PREFS = "SCHmiExport".freeze
  TMP_MATERIAL = "HMI_tmp_state".freeze
  # Optiuni de randare schimbate doar pentru imaginile obiectelor.
  OBJECT_RO = {
    "DrawHorizon" => false, "DrawGround" => false,
    "DrawHidden" => false, "DrawHiddenGeometry" => false, "DrawHiddenObjects" => false,
    "DisplayFog" => false, "DisplayWatermarks" => false,
  }.freeze
  SAVED_RO_KEYS = (OBJECT_RO.keys + ["BackgroundColor"]).freeze

  # Obiectele HMI: grupuri / componente cu numele de instanta HMI_<tip><nr>,
  # la orice adancime. path = instantele de la radacina pana la obiect inclusiv.
  def self.find_targets(entities, path, out)
    entities.each do |e|
      next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      info = Logic.parse_name(e.name)
      if info
        out << { inst: e, path: path + [e], tag: info[:tag], type: info[:type] }
      else
        find_targets(e.definition.entities, path + [e], out)
      end
    end
    out
  end

  def self.save_camera(view)
    c = view.camera
    { eye: c.eye, target: c.target, up: c.up, persp: c.perspective?,
      fov: c.fov, height: c.perspective? ? nil : c.height }
  end

  def self.restore_camera(view, s)
    c = Sketchup::Camera.new(s[:eye], s[:target], s[:up])
    c.perspective = s[:persp]
    if s[:persp]
      c.fov = s[:fov]
    else
      c.height = s[:height]
    end
    view.camera = c
  end

  def self.save_ro(ro, keys)
    keys.each_with_object({}) do |k, h|
      v = ro[k]
      h[k] = v unless v.nil?
    end
  end

  def self.apply_ro(ro, values)
    values.each { |k, v| ro[k] = v }
  end

  # Ascunde tot ce nu e pe drumul spre obiect (doar in operatia anulata dupa).
  def self.hide_others(model, path)
    ents = model.entities
    path.each do |inst|
      ents.each do |e|
        next if e == inst
        e.hidden = true if e.respond_to?(:hidden=) && e.is_a?(Sketchup::Drawingelement)
      end
      ents = inst.definition.entities
    end
  end

  def self.paint(model, inst, color)
    mat = model.materials[TMP_MATERIAL] || model.materials.add(TMP_MATERIAL)
    mat.color = Sketchup::Color.new(color)
    inst.material = mat
    paint_entities(inst.definition.entities, mat, {})
  end

  def self.paint_entities(entities, mat, seen)
    entities.each do |e|
      if e.is_a?(Sketchup::Face)
        e.material = mat
        e.back_material = mat
      elsif e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
        e.material = mat
        d = e.definition
        next if seen[d]
        seen[d] = true
        paint_entities(d.entities, mat, seen)
      end
    end
  end

  def self.write(view, file, width, height, transparent)
    ok = view.write_image(filename: file, width: width, height: height,
                          antialias: true, transparent: transparent, compression: 1.0)
    raise "write_image a esuat pentru #{file}" unless ok
  end

  def self.export(scene_name, width, height, out_dir)
    raise "Folderul trebuie sa fie sub C:\\Claude (ai dat: #{out_dir})" unless Logic.allowed_output?(out_dir)
    model = Sketchup.active_model
    view = model.active_view
    ro = model.rendering_options
    targets = find_targets(model.entities, [], [])
    raise "Nu am gasit obiecte HMI. Numele de instanta trebuie sa fie de forma HMI_P01, HMI_FT01 (Entity Info -> Instance)." if targets.empty?
    tags = targets.map { |t| t[:tag] }
    dups = tags.select { |t| tags.count(t) > 1 }.uniq
    raise "Nume HMI duplicate: #{dups.join(', ')}" unless dups.empty?

    FileUtils.mkdir_p(out_dir)
    tmp = File.join(out_dir, "_tmp")
    FileUtils.mkdir_p(tmp)

    savedCam = save_camera(view)
    savedRo = save_ro(ro, SAVED_RO_KEYS)
    rows = []
    log = []
    begin
      page = model.pages[scene_name]
      if page
        view.camera = page.camera
      else
        log << "Scena '#{scene_name}' nu exista; am folosit camera curenta."
      end

      # Fundal: toate obiectele HMI ascunse, cer si sol ca in stilul curent.
      model.start_operation("HMI fundal", true)
      begin
        targets.each { |t| t[:inst].hidden = true }
        write(view, File.join(out_dir, "BG.png"), width, height, false)
      ensure
        model.abort_operation
      end

      targets.each do |t|
        renders = {}
        box = nil
        Logic.states_for(t[:type]).each do |state, color|
          base = File.join(tmp, Logic.safe_file_name("#{t[:tag]}_#{state}"))
          pair = {}
          [[:black, "#000000"], [:white, "#ffffff"]].each do |bgName, bgColor|
            file = "#{base}_#{bgName}.bmp"
            model.start_operation("HMI #{t[:tag]} #{state}", true)
            begin
              hide_others(model, t[:path])
              paint(model, t[:inst], color) if color
              apply_ro(ro, OBJECT_RO)
              ro["BackgroundColor"] = Sketchup::Color.new(bgColor)
              write(view, file, width, height, false)
            ensure
              model.abort_operation
              apply_ro(ro, savedRo)
            end
            pair[bgName] = Logic.read_bmp(file)
          end
          renders[state] = pair
          box = Logic.union_box(box, Logic.object_bbox(pair[:black], pair[:white]))
        end
        if box.nil?
          log << "#{t[:tag]}: nu se vede in cadru, sarit."
          next
        end
        if box == [0, 0, width - 1, height - 1]
          log << "#{t[:tag]}: obiectul ocupa tot cadrul; probabil fundalul nu s-a putut elimina."
        end
        box = Logic.pad_box(box, 2, width, height)
        w = box[2] - box[0] + 1
        h = box[3] - box[1] + 1
        renders.each do |state, pair|
          name = "#{Logic.safe_file_name("#{t[:tag]}_#{state}")}.png"
          png = Logic.encode_png(w, h, Logic.compose_rgba(pair[:black], pair[:white], box))
          File.binwrite(File.join(out_dir, name), png)
          rows << { tag: t[:tag], state: state, file: name, x: box[0], y: box[1], w: w, h: h }
        end
      end

      File.write(File.join(out_dir, "pozitii.csv"), Logic.csv_lines(rows).join("\r\n") + "\r\n")
    ensure
      restore_camera(view, savedCam)
      apply_ro(ro, savedRo)
      FileUtils.rm_rf(tmp)
    end
    { files: rows.size + 1, objects: rows.map { |r| r[:tag] }.uniq.size, log: log }
  end

  def self.run_dialog
    model = Sketchup.active_model
    title = model.title.to_s.empty? ? "model" : model.title
    defaults = [
      Sketchup.read_default(PREFS, "scene", "HMI"),
      Sketchup.read_default(PREFS, "width", 1536),
      Sketchup.read_default(PREFS, "height", 864),
      File.join(Logic::OUTPUT_ROOT, "HMI", Logic.safe_file_name(title)).tr("/", "\\"),
    ]
    input = UI.inputbox(["Scena (camera)", "Latime px", "Inaltime px", "Folder iesire"], defaults, "HMI Export")
    return unless input
    scene, w, h, dir = input
    w = w.to_i
    h = h.to_i
    unless w.between?(64, 8192) && h.between?(64, 8192)
      UI.messagebox("Latimea si inaltimea trebuie sa fie intre 64 si 8192.")
      return
    end
    Sketchup.write_default(PREFS, "scene", scene)
    Sketchup.write_default(PREFS, "width", w)
    Sketchup.write_default(PREFS, "height", h)
    res = export(scene, w, h, dir)
    msg = "Gata: #{res[:objects]} obiecte, #{res[:files]} imagini in\n#{dir}"
    msg += "\n\n" + res[:log].join("\n") unless res[:log].empty?
    UI.messagebox(msg)
  rescue StandardError => e
    UI.messagebox("HMI Export: #{e.message}")
    puts "[HMI Export] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
  end

  unless file_loaded?(__FILE__)
    UI.menu("Plugins").add_item("HMI Export...") { run_dialog }
    file_loaded(__FILE__)
  end
end
