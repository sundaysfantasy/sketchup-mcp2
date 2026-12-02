require 'fileutils'
require 'json'
require_relative 'logic'
require_relative 'job'
require_relative 'scene'
require_relative 'show_tool'

module SCHmiExport
  TMP_MATERIAL = "HMI_tmp_state".freeze
  # Optiuni de randare schimbate pentru imaginile cu fundal eliminat.
  CUTOUT_RO = {
    "DrawHorizon" => false, "DrawGround" => false,
    "DrawHidden" => false, "DrawHiddenGeometry" => false, "DrawHiddenObjects" => false,
    "DisplayFog" => false, "DisplayWatermarks" => false,
  }.freeze
  # EdgeColorMode / ForegroundColor: schimbate la starile din modul "linii".
  # Randarea pentru masca de acoperire: umbrit simplu, culorile materialelor
  # (indiferent de stil), obiectul vopsit intr-o culoare unica.
  MASK_RO = { "RenderMode" => 2, "DisplayColorByLayer" => false }.freeze
  MASK_COLOR = "#ff00ff"
  SAVED_RO_KEYS = (CUTOUT_RO.keys + MASK_RO.keys + %w[BackgroundColor EdgeColorMode ForegroundColor]).freeze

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

  # Toate grupurile / componentele, la orice adancime, cu sau fara nume.
  # path = instantele de la radacina pana la obiect inclusiv.
  def self.find_all(entities, path = [], out = [])
    entities.each do |e|
      next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      p2 = path + [e]
      out << { inst: e, path: p2, name: e.name.to_s.strip, key: path_key(p2) }
      find_all(e.definition.entities, p2, out)
    end
    out
  end

  def self.path_key(path)
    path.map(&:entityID).join("/")
  end

  def self.attrs_of(inst)
    d = inst.attribute_dictionary(Logic::ATTR_DICT)
    d ? d.to_h : {}
  end

  def self.mark_of(inst)
    Logic.mark_state(attrs_of(inst))
  end

  def self.dynamic?(inst)
    mark_of(inst)[:dinamic]
  end

  # Marcheaza instantele (un pas de Undo). tip = nil -> Static.
  def self.set_mark(model, insts, tip)
    model.start_operation(tip ? "HMI: marcheaza dinamic" : "HMI: marcheaza static", true)
    insts.each do |i|
      Logic::LEGACY_KEYS.each { |k| i.delete_attribute(Logic::ATTR_DICT, k) }
      i.set_attribute(Logic::ATTR_DICT, "dinamic", !tip.nil?)
      i.set_attribute(Logic::ATTR_DICT, "tip", tip) if tip
    end
    model.commit_operation
  end

  # Conversia marcajelor vechi (export / export_bak) la "dinamic", o singura
  # data pe model. Intoarce cate obiecte s-au convertit.
  def self.ensure_migrated(model)
    return 0 if model.get_attribute(Logic::ATTR_DICT, "marcaje", 0).to_i >= 2
    todo = find_all(model.entities).map { |o| o[:inst] }.uniq.map { |i| [i, Logic.migrate_marks(attrs_of(i))] }.select { |_, m| m }
    model.start_operation("HMI: conversie marcaje", true)
    todo.each do |i, m|
      m[:delete].each { |k| i.delete_attribute(Logic::ATTR_DICT, k) }
      i.set_attribute(Logic::ATTR_DICT, "dinamic", m[:dinamic])
      i.set_attribute(Logic::ATTR_DICT, "tip", m[:tip]) if m[:dinamic]
    end
    model.set_attribute(Logic::ATTR_DICT, "marcaje", 2)
    model.commit_operation
    puts "[HMI Export] marcaje convertite: #{todo.size} obiecte (#{todo.count { |_, m| m[:dinamic] }} dinamice)"
    todo.size
  end

  def self.path_text(path)
    path[0...-1].map { |i| i.name.to_s.strip.empty? ? "(fara nume)" : i.name.strip }.join(" / ")
  end

  # Obiectele dinamice vizibile in view (SceneView sau CurrentView).
  # Intoarce {targets:, hidden: [nume nevazute], errors: [text]}.
  def self.dynamic_objects(model, view)
    all = find_all(model.entities).select { |o| dynamic?(o[:inst]) }
    vis, hid = all.partition { |o| view.path_visible?(o[:path]) }
    errors = []
    vis.each do |o|
      o[:tip] = mark_of(o[:inst])[:tip]
      o[:base] = Logic.file_base(o[:name])
    end
    unnamed = vis.select { |o| o[:base].empty? }
    errors << "Obiecte dinamice fara nume de instanta (in: #{unnamed.map { |o| path_text(o[:path]) }.uniq.join('; ')})." unless unnamed.empty?
    named = vis - unnamed
    insts = named.map { |o| o[:inst] }
    named.each do |o|
      outer = o[:path][0...-1].find { |i| insts.any? { |x| x.equal?(i) } }
      errors << "'#{o[:name]}' e in interiorul lui '#{outer.name}', marcat si el dinamic. Marcheaza-l Static pe unul." if outer
    end
    dups = Logic.duplicate_names(named.map { |o| o[:name] })
    errors << "Nume duplicate intre obiectele dinamice vizibile: #{dups.join(', ')}." unless dups.empty?
    { targets: named, hidden: hid.map { |o| o[:name].empty? ? "(fara nume)" : o[:name] }, errors: errors }
  end

  # Cheile obiectelor din selectie: obiectele selectate si cele din interiorul
  # grupurilor selectate.
  def self.in_selection?(model, path)
    sel = model.selection.to_a
    path.any? { |i| sel.any? { |e| e.equal?(i) } }
  end

  def self.read_manifest(dir)
    path = File.join(dir, Logic::MANIFEST)
    return nil unless File.file?(path)
    m = JSON.parse(File.read(path, encoding: "UTF-8"))
    m.is_a?(Hash) && m["obiecte"].is_a?(Hash) ? m : nil
  rescue JSON::ParserError
    nil
  end

  def self.save_camera(view)
    save_camera_of(view.camera)
  end

  def self.save_camera_of(c)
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

  # Modul "linii": culoarea starii pe toate muchiile (si silueta). Se pune la
  # loc in render_cutout, din valorile salvate ale stilului de export.
  def self.color_lines(ro, color)
    Logic.line_state_ro(color).each do |k, v|
      ro[k] = k == "ForegroundColor" ? Sketchup::Color.new(v) : v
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
  # O randare pentru masca de acoperire, fara umbre (o umbra a obiectului pe
  # geometria din fata lui ar parea "obiect vizibil"). Toate schimbarile se
  # anuleaza / pun la loc imediat.
  def self.render_mask(model, view, ro, saved_ro, file, width, height, label)
    si = model.shadow_info
    shadows = si["DisplayShadows"]
    model.start_operation(label, true)
    begin
      yield
      apply_ro(ro, CUTOUT_RO)
      apply_ro(ro, MASK_RO)
      ro["BackgroundColor"] = Sketchup::Color.new("#000000")
      si["DisplayShadows"] = false if shadows
      write(view, file, width, height)
    ensure
      model.abort_operation
      apply_ro(ro, saved_ro)
      si["DisplayShadows"] = shadows if shadows
    end
    Logic.read_bmp(file)
  end

  # Centrul obiectului in coordonate lume (path = instantele de la radacina).
  def self.world_center(path)
    tr = path.inject(Geom::Transformation.new) { |m, i| m * i.transformation }
    path.last.definition.bounds.center.transform(tr).to_a
  end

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

  # ---------- export pe pasi ----------

  MODE_LABELS = { "tot" => "Export complet", "obiecte" => "Export selectie" }.freeze

  # Pregateste exportul (fara sa schimbe nimic): setarile din fisier, scena,
  # obiectele dinamice vizibile in scena. mode: "tot" | "obiecte" (selectia).
  def self.build_job(model, cfg, mode)
    scene = SceneView.for_export(model, cfg["scena"])
    found = dynamic_objects(model, scene)
    raise found[:errors].join("\n") unless found[:errors].empty?
    targets = found[:targets]
    notes = []
    refa = []
    if mode == "obiecte"
      refa = targets.select { |t| in_selection?(model, t[:path]) }.map { |t| t[:name] }
      skipped = find_all(model.entities).select do |o|
        dynamic?(o[:inst]) && in_selection?(model, o[:path]) && !scene.path_visible?(o[:path])
      end
      unless skipped.empty?
        names = skipped.map { |o| o[:name].empty? ? "(fara nume)" : o[:name] }.uniq
        notes << "Sarite, nu se vad in scena '#{scene.name}': #{names.join(', ')}"
      end
    end
    Job.new(cfg, targets, scene, mode, refa, notes)
  end

  def self.short_list(names, max = 12)
    names.size > max ? "#{names.first(max).join(', ')} ... (+#{names.size - max})" : names.join(', ')
  end

  def self.confirm_text(job)
    lines = ["#{MODE_LABELS[job.mode]}", "",
             "Scena: #{job.scene_name}", "Folder: #{job.out_dir}",
             "Obiecte dinamice in scena: #{job.target_count}",
             "De randat: #{job.plan[:render].size}#{job.plan[:render].empty? ? '' : " (#{short_list(job.plan[:render])})"}",
             "Fundal: #{job.plan[:bg] ? 'da' : 'nu'}"]
    lines << "Se sterg fisierele pentru: #{short_list(job.plan[:remove])}" unless job.plan[:remove].empty?
    lines += [""] + job.log unless job.log.empty?
    lines << "" << "Pornesc?"
    lines.join("\n")
  end

  def self.result_message(job)
    msg = "Gata (#{MODE_LABELS[job.mode]}, scena #{job.scene_name}): #{job.plan[:bg] ? 'fundal refacut, ' : ''}" \
          "#{job.rendered} obiecte refacute; in export sunt #{job.rows.map { |r| r['obiect'] }.uniq.size} obiecte.\n#{job.out_dir}"
    msg += "\n\n" + job.log.join("\n") unless job.log.empty?
    msg
  end

  def self.js(code)
    @dialog.execute_script(code) if @dialog&.visible?
  end

  def self.js_message(text, cls)
    js("message(#{JSON.generate(text)}, #{JSON.generate(cls)})")
  end

  def self.js_progress(done, total, label)
    Sketchup.status_text = "HMI Export: pas #{[done + 1, total].min} / #{total} - #{label}"
    js("progress(#{done}, #{total}, #{JSON.generate(label)})")
  end

  def self.report_error(e)
    js("running(false)")
    js_message("Eroare: #{e.message}", "err")
    UI.messagebox("HMI Export: #{e.message}") unless @dialog&.visible?
    puts "[HMI Export] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
  end

  # Setarile se citesc din fisier la fiecare export, nu din fereastra.
  def self.start_export(mode)
    if @job && !@job.finished?
      UI.messagebox("Un export ruleaza deja.")
      return
    end
    model = Sketchup.active_model
    ensure_migrated(model)
    job = build_job(model, load_config, mode)
    return unless UI.messagebox(confirm_text(job), MB_OKCANCEL) == IDOK
    @job = job
    @cancel = false
    js("running(true)")
    js_progress(0, @job.total, @job.next_label)
    schedule_step
  rescue StandardError => e
    report_error(e)
  end

  def self.schedule_step
    UI.start_timer(0.05, false) { run_step }
  end

  def self.run_step
    job = @job
    return unless job
    if @cancel
      job.cancel!
      @job = nil
      Sketchup.status_text = ""
      js("running(false)")
      js_message("Export oprit. Imaginile deja scrise au ramas in folder.", "err")
      return
    end
    job.step!
    if job.finished?
      @job = nil
      Sketchup.status_text = ""
      js("running(false)")
      js_progress(job.total, job.total, "Gata")
      js_message(result_message(job), "ok")
      UI.messagebox(result_message(job)) unless @dialog&.visible?
    else
      js_progress(job.done, job.total, job.next_label)
      schedule_step
    end
  rescue StandardError => e
    @job = nil
    Sketchup.status_text = ""
    report_error(e)
  end

  # ---------- marcare, vizualizare ----------

  def self.type_keys
    stari = begin
      load_config["stari"]
    rescue StandardError
      Logic::DEFAULT_CONFIG["stari"]
    end
    stari.keys + [Logic::FARA_STARI]
  end

  def self.type_label(tip)
    tip == Logic::FARA_STARI ? "fara stari" : tip
  end

  def self.selected_instances(model)
    model.selection.to_a.select { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
  end

  def self.mark_selected(tip)
    model = Sketchup.active_model
    insts = selected_instances(model)
    return if insts.empty?
    ensure_migrated(model)
    set_mark(model, insts, tip)
    unnamed = insts.count { |i| i.name.to_s.strip.empty? }
    if tip && unnamed > 0
      UI.messagebox("#{unnamed} din obiectele marcate nu au nume de instanta (Entity Info -> Instance). " \
                    "Da-le nume inainte de export; din nume iese numele fisierului.")
    end
  end

  def self.context_menu(menu)
    model = Sketchup.active_model
    insts = selected_instances(model)
    return if insts.empty?
    sub = menu.add_submenu("HMI")
    if insts.size == 1
      m = mark_of(insts[0])
      status = m[:dinamic] ? "Stare: \u2713 Dinamic (#{type_label(m[:tip])})" : "Stare: static"
      current = m[:dinamic] ? m[:tip] : nil
    else
      n = insts.count { |i| dynamic?(i) }
      status = "Stare: #{insts.size} obiecte selectate, #{n} dinamice"
      current = nil
    end
    item = sub.add_item(status) {}
    sub.set_validation_proc(item) { MF_GRAYED }
    sub.add_separator
    dyn = sub.add_submenu("Dinamic")
    type_keys.each do |k|
      it = dyn.add_item(type_label(k)) { mark_selected(k) }
      dyn.set_validation_proc(it) { current == k ? MF_CHECKED : MF_ENABLED }
    end
    sub.add_item("Static") { mark_selected(nil) }
  end

  # Obiectele dinamice vizibile acum (vederea curenta), pentru afisare.
  def self.visible_dynamics(model)
    view = CurrentView.new
    find_all(model.entities).select { |o| dynamic?(o[:inst]) && view.path_visible?(o[:path]) }
  end

  def self.show_dynamics
    model = Sketchup.active_model
    list = visible_dynamics(model)
    dups = Logic.duplicate_names(list.map { |o| o[:name] }.reject(&:empty?))
    keys = type_keys
    items = list.map do |o|
      tip = mark_of(o[:inst])[:tip]
      bad = o[:name].empty? || dups.include?(o[:name])
      { name: o[:name].empty? ? "(fara nume)" : o[:name], tip: type_label(tip), corners: world_corners(o[:path]),
        color: bad ? ShowTool::BAD_COLOR : ShowTool::PALETTE[(keys.index(tip) || keys.size) % ShowTool::PALETTE.size], bad: bad }
    end
    model.select_tool(ShowTool.new(items))
  end

  def self.select_dynamics
    model = Sketchup.active_model
    list = visible_dynamics(model).map { |o| o[:inst] }.uniq
    model.selection.clear
    model.selection.add(list) unless list.empty?
    Sketchup.status_text = "HMI: #{list.size} obiecte dinamice vizibile selectate"
  end

  # Cele 8 colturi ale obiectului, in coordonate lume.
  def self.world_corners(path)
    tr = path.inject(Geom::Transformation.new) { |m, i| m * i.transformation }
    bb = path.last.definition.bounds
    (0..7).map { |k| bb.corner(k).transform(tr) }
  end

  # ---------- fereastra (setari + lista de control) ----------

  def self.config_mtime
    File.exist?(Logic::CONFIG_PATH) ? File.mtime(Logic::CONFIG_PATH).to_f : 0.0
  end

  # Toate obiectele dinamice (oricare ar fi vizibilitatea), pentru lista.
  def self.dynamic_rows(model)
    view = CurrentView.new
    find_all(model.entities).select { |o| dynamic?(o[:inst]) }.map do |o|
      { "key" => o[:key], "nume" => o[:name], "tip" => mark_of(o[:inst])[:tip],
        "cale" => path_text(o[:path]), "vizibil" => view.path_visible?(o[:path]) }
    end
  end

  def self.js_load
    cfg = load_config
    model = Sketchup.active_model
    data = cfg.reject { |k, _| k == "stari" }.merge("rows" => Logic.stari_to_rows(cfg["stari"]))
    js("load(#{JSON.generate(data)}, #{JSON.generate(model.pages.map(&:name))}, " \
       "#{JSON.generate(model.styles.map(&:name))}, #{JSON.generate(config_mtime)})")
    js("loadObjects(#{JSON.generate(dynamic_rows(model))})")
  rescue StandardError => e
    js_message("#{e.message}", "err")
  end

  # Tipurile schimbate in lista (un pas de Undo).
  def self.save_types(model, items)
    byKey = find_all(model.entities).map { |o| [o[:key], o[:inst]] }.to_h
    changes = items.map { |it| [byKey[it["key"]], it["tip"].to_s] }
                   .select { |i, tip| i && dynamic?(i) && !tip.empty? && mark_of(i)[:tip] != tip }
    return 0 if changes.empty?
    model.start_operation("HMI: tip obiecte", true)
    changes.each { |i, tip| i.set_attribute(Logic::ATTR_DICT, "tip", tip) }
    model.commit_operation
    changes.size
  end

  # Salveaza setarile si tipurile. Daca fisierul s-a schimbat de cand a fost
  # incarcat in fereastra, nu-l suprascrie: reincarca si cere confirmare.
  def self.run_action(action, data)
    if (data["mtime"].to_f - config_mtime).abs > 0.001
      js_load
      js_message("hmi_export.json s-a schimbat de cand ai deschis fereastra; am reincarcat setarile din fisier. " \
                 "Verifica si apasa din nou.", "err")
      return
    end
    values = data.reject { |k, _| %w[rows obiecte mtime].include?(k) }.merge("stari" => Logic.rows_to_stari(data["rows"] || []))
    cfg, errors = Logic.merge_config(values)
    unless errors.empty?
      js_message("Nu am salvat:\n- #{errors.join("\n- ")}", "err")
      return
    end
    FileUtils.mkdir_p(File.dirname(Logic::CONFIG_PATH))
    File.write(Logic::CONFIG_PATH, JSON.pretty_generate(cfg))
    model = Sketchup.active_model
    ensure_migrated(model)
    save_types(model, data["obiecte"] || [])
    js_load
    if MODE_LABELS.key?(action)
      start_export(action)
    else
      js_message("Salvat.", "ok")
    end
  end

  def self.show_settings
    if @dialog&.visible?
      @dialog.bring_to_front
      js_load
      return
    end
    @dialog = UI::HtmlDialog.new(dialog_title: "HMI Export", preferences_key: "SCHmiExport.settings",
                                 width: 760, height: 820, resizable: true, style: UI::HtmlDialog::STYLE_DIALOG)
    @dialog.set_file(File.join(__dir__, "settings.html"))
    @dialog.add_action_callback("ready") do |_ctx|
      js_load
      js("running(true)") if @job && !@job.finished?
    end
    @dialog.add_action_callback("submit") do |_ctx, action, json|
      begin
        run_action(action, JSON.parse(json))
      rescue StandardError => e
        report_error(e)
      end
    end
    @dialog.add_action_callback("refresh") { |_ctx| js_load }
    @dialog.add_action_callback("pick") do |_ctx, key|
      model = Sketchup.active_model
      o = find_all(model.entities).find { |x| x[:key] == key }
      if o
        model.selection.clear
        model.selection.add(o[:inst])
      end
    end
    @dialog.add_action_callback("cancel") { |_ctx| @cancel = true }
    @dialog.add_action_callback("close") { |_ctx| @dialog.close }
    @dialog.show
  end

  unless file_loaded?(__FILE__)
    menu = UI.menu("Plugins").add_submenu("HMI Export")
    menu.add_item("Export complet") { start_export("tot") }
    menu.add_item("Export selectie") { start_export("obiecte") }
    menu.add_separator
    menu.add_item("Arata dinamicele") { show_dynamics }
    menu.add_item("Selecteaza toate dinamicele") { select_dynamics }
    menu.add_separator
    menu.add_item("Setari...") { show_settings }
    UI.add_context_menu_handler { |m| context_menu(m) }
    file_loaded(__FILE__)
  end
end
