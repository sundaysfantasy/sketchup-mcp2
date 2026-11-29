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

  # ---------- export pe pasi + fereastra ----------

  def self.result_message(job)
    msg = "Gata: #{job.rows.map { |r| r[:tag] }.uniq.size} obiecte, #{job.rows.size + 1} imagini in\n#{job.out_dir}"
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

  def self.start_export(cfg)
    if @job && !@job.finished?
      js_message("Un export ruleaza deja.", "err")
      return
    end
    @job = Job.new(cfg)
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

  def self.dialog_data(cfg)
    model = Sketchup.active_model
    data = cfg.reject { |k, _| k == "stari" }.merge("rows" => Logic.stari_to_rows(cfg["stari"]))
    [data, model.pages.map(&:name), model.styles.map(&:name)]
  end

  # export_now: porneste exportul imediat ce fereastra e gata (meniul Export).
  def self.show_settings(export_now = false)
    if @dialog&.visible?
      @dialog.bring_to_front
      start_export(load_config) if export_now
      return
    end
    @dialog = UI::HtmlDialog.new(dialog_title: "HMI Export", preferences_key: "SCHmiExport.settings",
                                 width: 620, height: 780, resizable: true, style: UI::HtmlDialog::STYLE_DIALOG)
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
      args = dialog_data(cfg).map { |a| JSON.generate(a) }.join(", ")
      @dialog.execute_script("load(#{args})")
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
        data = JSON.parse(json)
        values = data.reject { |k, _| k == "rows" }.merge("stari" => Logic.rows_to_stari(data["rows"] || []))
        cfg, errors = Logic.merge_config(values)
        if errors.empty?
          FileUtils.mkdir_p(File.dirname(Logic::CONFIG_PATH))
          File.write(Logic::CONFIG_PATH, JSON.pretty_generate(cfg))
          if action == "export"
            start_export(cfg)
          else
            js_message("Salvat.", "ok")
          end
        else
          js_message("Nu am salvat:\n- #{errors.join("\n- ")}", "err")
        end
      rescue StandardError => e
        js("running(false)")
        js_message("Eroare: #{e.message}", "err")
        puts "[HMI Export] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
      end
    end
    @dialog.add_action_callback("cancel") { |_ctx| @cancel = true }
    @dialog.add_action_callback("close") { |_ctx| @dialog.close }
    @dialog.show
  end

  unless file_loaded?(__FILE__)
    menu = UI.menu("Plugins").add_submenu("HMI Export")
    menu.add_item("Export") { show_settings(true) }
    menu.add_item("Setari...") { show_settings }
    file_loaded(__FILE__)
  end
end
