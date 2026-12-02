require 'fileutils'
require 'json'
require_relative 'logic'
require_relative 'job'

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

  # Toate grupurile / componentele cu nume de instanta, la orice adancime.
  # path = instantele de la radacina pana la obiect inclusiv.
  def self.find_named(entities, path = [], out = [])
    entities.each do |e|
      next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      p2 = path + [e]
      name = e.name.to_s.strip
      out << { inst: e, path: p2, name: name, key: path_key(p2) } unless name.empty?
      find_named(e.definition.entities, p2, out)
    end
    out
  end

  def self.path_key(path)
    path.map(&:entityID).join("/")
  end

  def self.marked?(inst)
    inst.get_attribute(Logic::ATTR_DICT, "export", false) == true
  end

  def self.stored_type(inst)
    inst.get_attribute(Logic::ATTR_DICT, "tip", nil)
  end

  # Obiectele bifate la Export, verificate: nume unice (si ca fisier), fara
  # obiect bifat in interiorul altui obiect bifat.
  def self.export_targets(model)
    list = find_named(model.entities).select { |o| marked?(o[:inst]) }
    list.each do |o|
      o[:tip] = stored_type(o[:inst]) || "implicit"
      o[:base] = Logic.file_base(o[:name])
      raise "Numele '#{o[:name]}' nu da un nume de fisier valid." if o[:base].empty?
    end
    seen = {}
    list.each do |o|
      k = o[:base].downcase
      if seen[k]
        same = seen[k][:inst].equal?(o[:inst])
        raise "'#{o[:name]}' apare de doua ori: e intr-o componenta folosita de mai multe ori in model." if same
        raise "Nume care dau acelasi fisier: '#{seen[k][:name]}' si '#{o[:name]}'. Redenumeste unul."
      end
      seen[k] = o
    end
    insts = list.map { |o| o[:inst] }
    list.each do |o|
      outer = o[:path][0...-1].find { |i| insts.any? { |x| x.equal?(i) } }
      next unless outer
      raise "'#{o[:name]}' e in interiorul lui '#{outer.name}', bifat si el la Export. Debifeaza unul dintre ele."
    end
    list
  end

  # Randurile pentru lista din fereastra.
  # Grupurile care contin alte obiecte cu nume (statii, zone) nu apar: ele
  # raman in fundal. Apar doar daca sunt deja bifate, ca sa poata fi debifate.
  def self.object_rows(model, stari)
    keys = stari.keys
    all = find_named(model.entities)
    containers = {}
    all.each { |o| o[:path][0...-1].each { |i| containers[i.entityID] = true } }
    all.reject { |o| containers[o[:inst].entityID] && !marked?(o[:inst]) }.map do |o|
      { "key" => o[:key], "nume" => o[:name], "cale" => o[:path][0...-1].map { |i| i.name.to_s.strip.empty? ? "(fara nume)" : i.name }.join(" / "),
        "export" => marked?(o[:inst]), "tip" => stored_type(o[:inst]), "sugestie" => Logic.suggest_type(o[:name], keys) }
    end
  end

  # items: [{key, export, tip}]. Scrie atributele intr-un singur pas de Undo,
  # doar unde s-a schimbat ceva.
  def self.save_object_flags(model, items)
    byKey = find_named(model.entities).map { |o| [o[:key], o[:inst]] }.to_h
    changes = []
    items.each do |it|
      inst = byKey[it["key"]]
      next unless inst
      exp = it["export"] == true
      tip = it["tip"].to_s
      next if marked?(inst) == exp && (!exp || stored_type(inst) == tip)
      changes << [inst, exp, tip]
    end
    return 0 if changes.empty?
    model.start_operation("HMI Export: lista obiecte", true)
    changes.each do |inst, exp, tip|
      inst.set_attribute(Logic::ATTR_DICT, "export", exp)
      inst.set_attribute(Logic::ATTR_DICT, "tip", tip) if exp
    end
    model.commit_operation
    changes.size
  end

  # Cheile randurilor pentru selectia curenta. exact: doar obiectele selectate;
  # altfel si obiectele numite din interiorul grupurilor selectate.
  def self.selection_keys(model, exact)
    sel = model.selection.to_a
    find_named(model.entities).select do |o|
      exact ? sel.any? { |e| e.equal?(o[:inst]) } : o[:path].any? { |i| sel.any? { |e| e.equal?(i) } }
    end.map { |o| o[:key] }
  end

  # Selecteaza obiectul in model; daca e in alt context decat cel deschis,
  # selecteaza grupul de pe primul nivel care il contine.
  def self.select_key(model, key)
    o = find_named(model.entities).find { |x| x[:key] == key }
    return nil unless o
    ents = model.active_entities
    pick = o[:path].reverse.find { |i| ents.to_a.any? { |e| e.equal?(i) } } || o[:path].first
    model.selection.clear
    model.selection.add(pick)
    pick.equal?(o[:inst]) ? nil : "Selectat '#{pick.name.to_s.strip.empty? ? '(fara nume)' : pick.name}', care contine '#{o[:name]}'."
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

  # ---------- export pe pasi + fereastra ----------

  MODE_LABELS = { "tot" => "export complet", "obiecte" => "obiecte alese", "fundal" => "doar fundal" }.freeze

  def self.result_message(job)
    msg = "Gata (#{MODE_LABELS[job.mode]}): #{job.plan[:bg] ? 'fundal refacut, ' : ''}#{job.rendered} obiecte refacute; " \
          "in export sunt #{job.rows.map { |r| r['obiect'] }.uniq.size} obiecte.\n#{job.out_dir}"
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
    js("progress(#{done}, #{total}, #{JSON.generate(label)})")
  end

  def self.start_export(cfg, mode = "tot", refa = [])
    if @job && !@job.finished?
      js_message("Un export ruleaza deja.", "err")
      return
    end
    @job = Job.new(cfg, mode, refa)
    @cancel = false
    js("running(true)")
    js_progress(0, @job.total, @job.next_label)
    schedule_step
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
      js("running(false)")
      js_message("Export oprit. Imaginile deja scrise au ramas in folder.", "err")
      return
    end
    job.step!
    if job.finished?
      @job = nil
      js("running(false)")
      js_progress(job.total, job.total, "Gata")
      js_message(result_message(job), "ok")
      js_last_export(job.out_dir)
      UI.messagebox(result_message(job)) unless @dialog&.visible?
    else
      js_progress(job.done, job.total, job.next_label)
      schedule_step
    end
  rescue StandardError => e
    @job = nil
    js("running(false)")
    js_message("Eroare: #{e.message}", "err")
    UI.messagebox("HMI Export: #{e.message}") unless @dialog&.visible?
    puts "[HMI Export] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
  end

  def self.last_export_info(cfg)
    dir = Logic.output_dir(cfg["folder"], Sketchup.active_model.title)
    m = read_manifest(dir)
    m ? { "data" => m["data"], "obiecte" => m["obiecte"].keys, "folder" => dir } : { "obiecte" => [], "folder" => dir }
  rescue StandardError
    { "obiecte" => [] }
  end

  def self.js_last_export(_dir)
    js("lastExport(#{JSON.generate(last_export_info(@cfg || Logic::DEFAULT_CONFIG))})")
  end

  def self.js_objects(cfg)
    js("loadObjects(#{JSON.generate(object_rows(Sketchup.active_model, cfg['stari']))}, #{JSON.generate(last_export_info(cfg))})")
  end

  def self.dialog_data(cfg)
    model = Sketchup.active_model
    data = cfg.reject { |k, _| k == "stari" }.merge("rows" => Logic.stari_to_rows(cfg["stari"]))
    [data, model.pages.map(&:name), model.styles.map(&:name)]
  end

  def self.run_action(action, data)
    values = data.reject { |k, _| %w[rows obiecte refa].include?(k) }.merge("stari" => Logic.rows_to_stari(data["rows"] || []))
    cfg, errors = Logic.merge_config(values)
    unless errors.empty?
      js_message("Nu am salvat:\n- #{errors.join("\n- ")}", "err")
      return
    end
    FileUtils.mkdir_p(File.dirname(Logic::CONFIG_PATH))
    File.write(Logic::CONFIG_PATH, JSON.pretty_generate(cfg))
    @cfg = cfg
    model = Sketchup.active_model
    save_object_flags(model, data["obiecte"] || [])
    if MODE_LABELS.key?(action)
      byKey = find_named(model.entities).map { |o| [o[:key], o[:name]] }.to_h
      refa = Array(data["refa"]).map { |k| byKey[k] }.compact
      start_export(cfg, action, refa)
    else
      js_message("Salvat.", "ok")
      js_objects(cfg)
    end
  end

  # export_now: porneste exportul complet imediat ce fereastra e gata (meniul Export).
  def self.show_settings(export_now = false)
    if @dialog&.visible?
      @dialog.bring_to_front
      start_export(load_config) if export_now
      return
    end
    @dialog = UI::HtmlDialog.new(dialog_title: "HMI Export", preferences_key: "SCHmiExport.settings",
                                 width: 760, height: 820, resizable: true, style: UI::HtmlDialog::STYLE_DIALOG)
    @dialog.set_file(File.join(__dir__, "settings.html"))
    @dialog.add_action_callback("ready") do |_ctx|
      begin
        cfg = load_config
        ok = true
      rescue StandardError => e
        js_message("#{e.message}\nAm incarcat valorile implicite.", "err")
        cfg = Logic::DEFAULT_CONFIG
        ok = false
      end
      @cfg = cfg
      args = dialog_data(cfg).map { |a| JSON.generate(a) }.join(", ")
      @dialog.execute_script("load(#{args})")
      js_objects(cfg)
      if @job && !@job.finished?
        js("running(true)")
      elsif export_now && ok
        export_now = false
        begin
          start_export(cfg)
        rescue StandardError => e
          js_message("Eroare: #{e.message}", "err")
        end
      end
    end
    @dialog.add_action_callback("submit") do |_ctx, action, json|
      begin
        run_action(action, JSON.parse(json))
      rescue StandardError => e
        js("running(false)")
        js_message("Eroare: #{e.message}", "err")
        puts "[HMI Export] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
      end
    end
    @dialog.add_action_callback("refresh") { |_ctx| js_objects(@cfg || Logic::DEFAULT_CONFIG) }
    @dialog.add_action_callback("pick") do |_ctx, key|
      note = select_key(Sketchup.active_model, key)
      js_message(note || "", "")
    end
    @dialog.add_action_callback("selkeys") do |_ctx, which|
      keys = selection_keys(Sketchup.active_model, which == "export")
      js("applySelection(#{JSON.generate(which)}, #{JSON.generate(keys)})")
    end
    @dialog.add_action_callback("cancel") { |_ctx| @cancel = true }
    @dialog.add_action_callback("close") { |_ctx| @dialog.close }
    @dialog.show
  end

  unless file_loaded?(__FILE__)
    menu = UI.menu("Plugins").add_submenu("HMI Export")
    menu.add_item("Export complet") { show_settings(true) }
    menu.add_item("Obiecte si setari...") { show_settings }
    file_loaded(__FILE__)
  end
end
