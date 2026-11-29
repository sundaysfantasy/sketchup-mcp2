require 'fileutils'
require 'json'
require_relative 'logic'

module SCHmiExport
  TMP_MATERIAL = "HMI_tmp_state".freeze
  # Optiuni de randare schimbate pentru imaginile cu fundal eliminat.
  CUTOUT_RO = {
    "DrawHorizon" => false, "DrawGround" => false,
    "DrawHidden" => false, "DrawHiddenGeometry" => false, "DrawHiddenObjects" => false,
    "DisplayFog" => false, "DisplayWatermarks" => false,
  }.freeze
  SAVED_RO_KEYS = (CUTOUT_RO.keys + ["BackgroundColor"]).freeze

  # ---------- configurare ----------

  def self.load_config
    path = Logic::CONFIG_PATH
    unless File.exist?(path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, JSON.pretty_generate(Logic::DEFAULT_CONFIG))
    end
    user = JSON.parse(File.read(path, encoding: "UTF-8"))
    cfg, errors = Logic.merge_config(user)
    raise "Erori in #{path}:\n- #{errors.join("\n- ")}" unless errors.empty?
    cfg
  rescue JSON::ParserError => e
    raise "#{path} nu e JSON valid: #{e.message.lines.first}"
  end

  # ---------- model ----------

  # Obiectele HMI: grupuri / componente cu numele de instanta <prefix><tip><nr>,
  # la orice adancime. path = instantele de la radacina pana la obiect inclusiv.
  def self.find_targets(entities, path, out, prefix)
    entities.each do |e|
      next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      info = Logic.parse_name(e.name, prefix)
      if info
        out << { inst: e, path: path + [e], tag: info[:tag], type: info[:type] }
      else
        find_targets(e.definition.entities, path + [e], out, prefix)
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

  # Ascunde tot ce nu e pe drumul spre obiect.
  def self.hide_others(model, path)
    ents = model.entities
    path.each do |inst|
      ents.each do |e|
        next if e == inst
        e.hidden = true if e.is_a?(Sketchup::Drawingelement)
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

  def self.write(view, file, width, height)
    ok = view.write_image(filename: file, width: width, height: height,
                          antialias: true, transparent: false, compression: 1.0)
    raise "write_image a esuat pentru #{file}" unless ok
  end

  # Randeaza ce lasa blocul vizibil, o data pe negru si o data pe alb, intr-o
  # operatie anulata dupa fiecare randare (modelul ramane neschimbat).
  # Intoarce {black: Bmp, white: Bmp}.
  def self.render_cutout(model, view, ro, saved_ro, base, width, height, label)
    pair = {}
    [[:black, "#000000"], [:white, "#ffffff"]].each do |bgName, bgColor|
      file = "#{base}_#{bgName}.bmp"
      model.start_operation(label, true)
      begin
        yield
        apply_ro(ro, CUTOUT_RO)
        ro["BackgroundColor"] = Sketchup::Color.new(bgColor)
        write(view, file, width, height)
      ensure
        model.abort_operation
        apply_ro(ro, saved_ro)
      end
      pair[bgName] = Logic.read_bmp(file)
    end
    pair
  end

  # ---------- export ----------

  def self.export(cfg)
    model = Sketchup.active_model
    view = model.active_view
    ro = model.rendering_options
    width = cfg["latime"]
    height = cfg["inaltime"]
    outDir = Logic.output_dir(cfg["folder"], model.title)
    raise "Folderul trebuie sa fie sub C:\\Claude (ai dat: #{outDir})" unless Logic.allowed_output?(outDir)

    targets = find_targets(model.entities, [], [], cfg["prefix"])
    raise "Nu am gasit obiecte cu numele de instanta #{cfg['prefix']}<tip><nr> (ex. #{cfg['prefix']}P01). Se seteaza in Entity Info -> Instance." if targets.empty?
    tags = targets.map { |t| t[:tag] }
    dups = tags.select { |t| tags.count(t) > 1 }.uniq
    raise "Nume HMI duplicate: #{dups.join(', ')}" unless dups.empty?

    FileUtils.mkdir_p(outDir)
    tmp = File.join(outDir, "_tmp")
    FileUtils.mkdir_p(tmp)

    styles = model.styles
    origStyle = styles.selected_style
    exportStyle = nil
    unless cfg["stil"].empty?
      exportStyle = styles[cfg["stil"]]
      raise "Stilul '#{cfg['stil']}' nu exista in model" unless exportStyle
    end
    savedCam = save_camera(view)
    rows = []
    log = []
    savedRo = nil
    begin
      if exportStyle && exportStyle != origStyle
        # Modificarile nesalvate din stilul curent s-ar pierde la schimbare.
        if styles.active_style_changed
          styles.update_selected_style
          log << "Modificarile din stilul '#{origStyle.name}' au fost salvate in stil inainte de export."
        end
        styles.selected_style = exportStyle
      end
      savedRo = save_ro(ro, SAVED_RO_KEYS)
      page = model.pages[cfg["scena"]]
      if page
        view.camera = page.camera
      else
        log << "Scena '#{cfg['scena']}' nu exista; am folosit camera curenta."
      end

      # Randarile se fac la (latime x inaltime) x ss si se micsoreaza la final:
      # liniile ies proportional mai subtiri si marginile mai fine.
      ss = cfg["supersampling"]
      bigW = width * ss
      bigH = height * ss
      black = [0, 0, 0]
      white = [255, 255, 255]

      # Fundal: obiectele HMI ascunse, cadru intreg.
      hideTargets = -> { targets.each { |t| t[:inst].hidden = true } }
      bgFile = File.join(outDir, "BG.png")
      full = [0, 0, width - 1, height - 1]
      if cfg["fundal_transparent"]
        pair = render_cutout(model, view, ro, savedRo, File.join(tmp, "BG"), bigW, bigH, "HMI fundal") { hideTargets.call }
        rb = Logic.downsample(pair[:black], [0, 0, bigW - 1, bigH - 1], ss, black)
        rw = Logic.downsample(pair[:white], [0, 0, bigW - 1, bigH - 1], ss, white)
        File.binwrite(bgFile, Logic.encode_png(width, height, Logic.compose_rgba(rb, rw, full)))
      else
        bigFile = File.join(tmp, "BG_big.bmp")
        model.start_operation("HMI fundal", true)
        begin
          hideTargets.call
          write(view, bigFile, bigW, bigH)
        ensure
          model.abort_operation
        end
        r = Logic.downsample(Logic.read_bmp(bigFile), [0, 0, bigW - 1, bigH - 1], ss, black)
        rgba = Logic.compose_rgba(r, r, full)
        File.binwrite(bgFile, Logic.encode_png(width, height, rgba))
      end

      targets.each do |t|
        renders = {}
        box = nil
        padBig = cfg["margine_px"] * ss
        Logic.states_for(t[:type], cfg["stari"]).each do |state, color|
          base = File.join(tmp, Logic.safe_file_name("#{t[:tag]}_#{state}"))
          pair = render_cutout(model, view, ro, savedRo, base, bigW, bigH, "HMI #{t[:tag]} #{state}") do
            hide_others(model, t[:path])
            paint(model, t[:inst], color) if color
          end
          hi = Logic.object_bbox(pair[:black], pair[:white])
          next unless hi
          hi = Logic.align_box(Logic.pad_box(hi, padBig, bigW, bigH), ss, bigW, bigH)
          rb = Logic.downsample(pair[:black], hi, ss, black)
          rw = Logic.downsample(pair[:white], hi, ss, white)
          renders[state] = [rb, rw]
          box = Logic.union_box(box, [rb.ox, rb.oy, rb.ox + rb.width - 1, rb.oy + rb.height - 1])
        end
        if box.nil?
          log << "#{t[:tag]}: nu se vede in cadru, sarit."
          next
        end
        if box == full
          log << "#{t[:tag]}: obiectul ocupa tot cadrul; probabil fundalul nu s-a putut elimina."
        end
        w = box[2] - box[0] + 1
        h = box[3] - box[1] + 1
        renders.each do |state, (rb, rw)|
          name = "#{Logic.safe_file_name("#{t[:tag]}_#{state}")}.png"
          File.binwrite(File.join(outDir, name), Logic.encode_png(w, h, Logic.compose_rgba(rb, rw, box)))
          rows << { tag: t[:tag], state: state, file: name, x: box[0], y: box[1], w: w, h: h }
        end
      end

      File.write(File.join(outDir, "pozitii.csv"), Logic.csv_lines(rows).join("\r\n") + "\r\n")
    ensure
      apply_ro(ro, savedRo) if savedRo
      styles.selected_style = origStyle if styles.selected_style != origStyle
      restore_camera(view, savedCam)
      FileUtils.rm_rf(tmp)
    end
    { dir: outDir, files: rows.size + 1, objects: rows.map { |r| r[:tag] }.uniq.size, log: log }
  end

  # ---------- meniu si fereastra ----------

  def self.result_message(res)
    msg = "Gata: #{res[:objects]} obiecte, #{res[:files]} imagini in\n#{res[:dir]}"
    msg += "\n\n" + res[:log].join("\n") unless res[:log].empty?
    msg
  end

  def self.run_export
    res = export(load_config)
    UI.messagebox(result_message(res))
  rescue StandardError => e
    UI.messagebox("HMI Export: #{e.message}")
    puts "[HMI Export] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
  end

  def self.dialog_data(cfg)
    model = Sketchup.active_model
    data = cfg.reject { |k, _| k == "stari" }.merge("rows" => Logic.stari_to_rows(cfg["stari"]))
    [data, model.pages.map(&:name), model.styles.map(&:name)]
  end

  def self.js_message(dialog, text, cls)
    dialog.execute_script("message(#{JSON.generate(text)}, #{JSON.generate(cls)})")
  end

  def self.show_settings
    if @dialog&.visible?
      @dialog.bring_to_front
      return
    end
    @dialog = UI::HtmlDialog.new(dialog_title: "HMI Export - setari", preferences_key: "SCHmiExport.settings",
                                 width: 620, height: 720, resizable: true, style: UI::HtmlDialog::STYLE_DIALOG)
    @dialog.set_file(File.join(__dir__, "settings.html"))
    @dialog.add_action_callback("ready") do |_ctx|
      begin
        cfg = load_config
      rescue StandardError => e
        js_message(@dialog, "#{e.message}\nAm incarcat valorile implicite.", "err")
        cfg = Logic::DEFAULT_CONFIG
      end
      args = dialog_data(cfg).map { |a| JSON.generate(a) }.join(", ")
      @dialog.execute_script("load(#{args})")
    end
    @dialog.add_action_callback("submit") do |_ctx, action, json|
      begin
        data = JSON.parse(json)
        values = data.reject { |k, _| k == "rows" }.merge("stari" => Logic.rows_to_stari(data["rows"] || []))
        cfg, errors = Logic.merge_config(values)
        if errors.empty?
          FileUtils.mkdir_p(File.dirname(Logic::CONFIG_PATH))
          File.write(Logic::CONFIG_PATH, JSON.pretty_generate(cfg))
          if action == "export"
            js_message(@dialog, result_message(export(cfg)), "ok")
          else
            js_message(@dialog, "Salvat.", "ok")
          end
        else
          js_message(@dialog, "Nu am salvat:\n- #{errors.join("\n- ")}", "err")
        end
      rescue StandardError => e
        js_message(@dialog, "Eroare: #{e.message}", "err")
        puts "[HMI Export] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
      end
    end
    @dialog.add_action_callback("close") { |_ctx| @dialog.close }
    @dialog.show
  end

  unless file_loaded?(__FILE__)
    menu = UI.menu("Plugins").add_submenu("HMI Export")
    menu.add_item("Export") { run_export }
    menu.add_item("Setari...") { show_settings }
    file_loaded(__FILE__)
  end
end
