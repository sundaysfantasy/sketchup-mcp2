require 'fileutils'
require 'json'

module SCHmiExport
  # Exportul impartit in pasi mici. Fiecare pas ruleaza intr-un UI.start_timer
  # separat, ca SketchUp si fereastra sa se poata redesena intre pasi
  # (bara de progres, butonul Opreste).
  class Job
    BLACK = [0, 0, 0].freeze
    WHITE = [255, 255, 255].freeze

    attr_reader :total, :done, :log, :out_dir, :rows, :plan, :mode, :rendered

    # targets = obiectele dinamice vizibile in scena (SCHmiExport.dynamic_objects),
    # scene = SceneView. mode: "tot" | "obiecte"; refa = numele obiectelor de
    # refacut (doar la "obiecte"); notes = mesaje de afisat.
    def initialize(cfg, targets, scene, mode = "tot", refa = [], notes = [])
      @cfg = cfg
      @mode = mode
      @scene = scene
      @model = Sketchup.active_model
      @view = @model.active_view
      @ro = @model.rendering_options
      @width = cfg["latime"]
      @height = cfg["inaltime"]
      @ss = cfg["supersampling"]
      @bigW = @width * @ss
      @bigH = @height * @ss
      @full = [0, 0, @width - 1, @height - 1]
      @out_dir = Logic.output_dir(cfg["folder"], @model.title, scene.name)
      raise "Folderul trebuie sa fie sub C:\\Claude (ai dat: #{@out_dir})" unless Logic.allowed_output?(@out_dir)

      @targets = targets
      @styles = @model.styles
      @exportStyle = nil
      unless cfg["stil"].empty?
        @exportStyle = @styles[cfg["stil"]]
        raise "Stilul '#{cfg['stil']}' nu exista in model" unless @exportStyle
      end

      @log = notes.dup
      @exportCam = SCHmiExport.save_camera_of(scene.page.camera)
      @fingerprint = Logic.fingerprint(cfg, @exportCam)
      @prev = SCHmiExport.read_manifest(@out_dir)
      if mode != "tot" && @prev
        diff = Logic.fingerprint_diff(@prev["amprenta"], @fingerprint)
        unless diff.empty?
          raise "Fata de ultimul export s-a schimbat: #{diff.join(', ')}. Pozitiile nu s-ar mai potrivi; fa export complet."
        end
      end
      current = @targets.map { |t| [t[:name], t[:tip]] }.to_h
      @plan = Logic.plan(mode, @prev, current, refa)
      @log.concat(@plan[:notes])
      @log << "Niciun obiect dinamic vizibil in scena: se exporta doar fundalul." if @targets.empty?

      @rows = []
      @objects = {}
      @steps = build_steps
      @total = @steps.size
      @done = 0
      @started = false
      @finished = false
    end

    def finished?
      @finished
    end

    def scene_name
      @scene.name
    end

    def target_count
      @targets.size
    end

    # Textul pasului urmator, pentru bara de progres.
    def next_label
      @steps[@done] ? @steps[@done][:label] : "Gata"
    end

    # Ruleaza un pas. La eroare face curatenia si arunca mai departe.
    def step!
      start! unless @started
      s = @steps[@done]
      send(s[:kind], *s[:args])
      @done += 1
      finish! if @done >= @total
    rescue StandardError
      cleanup!
      raise
    end

    def cancel!
      cleanup!
    end

    private

    def build_steps
      steps = []
      if @plan[:bg]
        steps << { kind: :bg_render, args: [], label: "Fundal: randare" }
        steps << { kind: :bg_process, args: [], label: "Fundal: calcul transparenta" }
      end
      toRender = @targets.select { |t| @plan[:render].include?(t[:name]) }
      @mask = @cfg["taie_acoperite"] && !toRender.empty?
      steps << { kind: :mask_base_render, args: [], label: "Masca: randare fara obiecte" } if @mask
      toRender.each do |t|
        Logic.states_for(t[:tip], @cfg["stari"]).each do |state, color|
          what = state.empty? ? t[:name] : "#{t[:name]} #{state}"
          steps << { kind: :obj_render, args: [t, state, color], label: "#{what}: randare" }
          steps << { kind: :obj_process, args: [t, state], label: "#{what}: decupare" }
        end
        if @mask
          steps << { kind: :mask_render, args: [t], label: "#{t[:name]}: masca acoperire, randare" }
          steps << { kind: :mask_process, args: [t], label: "#{t[:name]}: masca acoperire, calcul" }
        end
        steps << { kind: :obj_write, args: [t], label: "#{t[:name]}: scriere PNG" }
      end
      steps << { kind: :write_result, args: [], label: "pozitii.csv" }
      steps
    end

    def start!
      @started = true
      FileUtils.mkdir_p(@out_dir)
      @tmp = File.join(@out_dir, "_tmp")
      FileUtils.mkdir_p(@tmp)
      @origStyle = @styles.selected_style
      if @exportStyle && @exportStyle != @origStyle
        # Modificarile nesalvate din stilul curent s-ar pierde la schimbare.
        if @styles.active_style_changed
          @styles.update_selected_style
          @log << "Modificarile din stilul '#{@origStyle.name}' au fost salvate in stil inainte de export."
        end
        @styles.selected_style = @exportStyle
      end
      @savedRo = SCHmiExport.save_ro(@ro, SCHmiExport::SAVED_RO_KEYS)
      @savedCam = SCHmiExport.save_camera(@view)
    end

    # Camera se pune la fiecare randare: intre pasi se poate misca vederea.
    def use_export_camera
      SCHmiExport.restore_camera(@view, @exportCam)
    end

    def hide_targets
      @targets.each { |t| t[:inst].hidden = true }
    end

    # O randare cu scena aplicata (in blocul randarii); dupa ea, starea modelului
    # (tag-uri, foldere, obiecte ascunse) se pune la loc chiar daca anularea
    # operatiei n-a facut-o.
    def scened
      yield
    ensure
      @scene.restore!
    end

    def bg_render
      use_export_camera
      if @cfg["fundal_transparent"]
        @bgPair = scened do
          SCHmiExport.render_cutout(@model, @view, @ro, @savedRo, File.join(@tmp, "BG"), @bigW, @bigH, "HMI fundal") do
            @scene.apply!
            hide_targets
          end
        end
      else
        file = File.join(@tmp, "BG_big.bmp")
        @model.start_operation("HMI fundal", true)
        begin
          @scene.apply!
          hide_targets
          SCHmiExport.write(@view, file, @bigW, @bigH)
        ensure
          @model.abort_operation
          @scene.restore!
        end
        bmp = Logic.read_bmp(file)
        @bgPair = { black: bmp, white: bmp }
      end
    end

    def bg_process
      bigBox = [0, 0, @bigW - 1, @bigH - 1]
      rb = Logic.downsample(@bgPair[:black], bigBox, @ss, BLACK)
      rw = @bgPair[:white].equal?(@bgPair[:black]) ? rb : Logic.downsample(@bgPair[:white], bigBox, @ss, WHITE)
      File.binwrite(File.join(@out_dir, "BG.png"), Logic.encode_png(@width, @height, Logic.compose_rgba(rb, rw, @full)))
      @bgPair = nil
    end

    def obj_render(t, state, color)
      use_export_camera
      base = File.join(@tmp, "obj_#{@done}")
      @pair = scened do
        SCHmiExport.render_cutout(@model, @view, @ro, @savedRo, base, @bigW, @bigH, "HMI #{t[:name]} #{state}") do
          @scene.apply!
          SCHmiExport.hide_others(@model, t[:path])
          if @cfg["colorare_stari"] == "linii"
            SCHmiExport.color_lines(@ro, color)
          elsif color
            SCHmiExport.paint(@model, t[:inst], color)
          end
        end
      end
    end

    def obj_process(t, state)
      t[:renders] ||= {}
      hi = Logic.object_bbox(@pair[:black], @pair[:white])
      if hi
        hi = Logic.align_box(Logic.pad_box(hi, @cfg["margine_px"] * @ss, @bigW, @bigH), @ss, @bigW, @bigH)
        rb = Logic.downsample(@pair[:black], hi, @ss, BLACK)
        rw = Logic.downsample(@pair[:white], hi, @ss, WHITE)
        t[:renders][state] = [rb, rw]
        t[:box] = Logic.union_box(t[:box], [rb.ox, rb.oy, rb.ox + rb.width - 1, rb.oy + rb.height - 1])
      end
      @pair = nil
    end

    def mask_base_render
      use_export_camera
      @maskBase = scened do
        SCHmiExport.render_mask(@model, @view, @ro, @savedRo, File.join(@tmp, "masca_baza.bmp"),
                                @bigW, @bigH, "HMI masca") do
          @scene.apply!
          hide_targets
        end
      end
    end

    # Obiectul vopsit cu o culoare unica, celelalte obiecte dinamice ascunse,
    # geometria statica vizibila (cea care il poate acoperi).
    def mask_render(t)
      return unless t[:box]
      use_export_camera
      @maskObj = scened do
        SCHmiExport.render_mask(@model, @view, @ro, @savedRo, File.join(@tmp, "masca_obj.bmp"),
                                @bigW, @bigH, "HMI masca #{t[:name]}") do
          @scene.apply!
          @targets.each { |o| o[:inst].hidden = true unless o.equal?(t) }
          SCHmiExport.paint(@model, t[:inst], SCHmiExport::MASK_COLOR)
        end
      end
    end

    def mask_process(t)
      return unless t[:box]
      t[:coverage] = Logic.coverage(@maskObj, @maskBase, t[:box], @ss)
      @maskObj = nil
      if t[:coverage].each_byte.none? { |c| c > 0 }
        @log << "#{t[:name]}: e acoperit complet de alte obiecte; imaginile ies transparente."
      end
    end

    def obj_write(t)
      old = @prev && @prev["obiecte"][t[:name]]
      delete_files(old["fisiere"]) if old
      files = []
      @objects[t[:name]] = { "tip" => t[:tip], "fisiere" => files }
      box = t[:box]
      if box.nil?
        @log << "#{t[:name]}: nu se vede in cadru, sarit."
        return
      end
      @log << "#{t[:name]}: obiectul ocupa tot cadrul; probabil fundalul nu s-a putut elimina." if box == @full
      w = box[2] - box[0] + 1
      h = box[3] - box[1] + 1
      t[:renders].each do |state, (rb, rw)|
        name = Logic.state_file(t[:base], state)
        rgba = Logic.compose_rgba(rb, rw, box)
        rgba = Logic.apply_coverage(rgba, t[:coverage]) if t[:coverage]
        File.binwrite(File.join(@out_dir, name), Logic.encode_png(w, h, rgba))
        files << name
        @rows << { "obiect" => t[:name], "stare" => state, "fisier" => name, "x" => box[0], "y" => box[1], "latime" => w, "inaltime" => h }
      end
      t[:renders] = nil
      t[:coverage] = nil
    end

    # Sterge doar fisiere .png din folderul de iesire, dupa nume simplu.
    def delete_files(names)
      Array(names).each do |n|
        f = File.basename(n.to_s)
        next unless f.downcase.end_with?(".png") && f != "BG.png"
        path = File.join(@out_dir, f)
        File.delete(path) if File.file?(path)
      end
    end

    # pozitii.csv si manifestul: obiectele nerefacute isi pastreaza randurile.
    def write_result
      @plan[:remove].each { |n| delete_files(@prev["obiecte"][n]["fisiere"]) }
      prevRows = @prev ? Array(@prev["randuri"]) : []
      rows = []
      objects = {}
      @targets.each do |t|
        n = t[:name]
        if @objects.key?(n)
          objects[n] = @objects[n]
          rows.concat(@rows.select { |r| r["obiect"] == n })
        else
          objects[n] = @prev["obiecte"][n]
          rows.concat(prevRows.select { |r| r["obiect"] == n })
        end
      end
      eye = @exportCam[:eye]
      target = @exportCam[:target]
      order = Logic.layer_order(@targets.map { |t| [t[:name], Logic.view_depth(eye, target, SCHmiExport.world_center(t[:path]))] })
      rows = rows.map { |r| r.merge("ordine" => order[r["obiect"]]) }
      File.write(File.join(@out_dir, "pozitii.csv"), Logic.csv_lines(rows).join("\r\n") + "\r\n")
      manifest = { "data" => Time.now.strftime("%Y-%m-%d %H:%M"), "amprenta" => @fingerprint,
                   "obiecte" => objects, "randuri" => rows }
      File.write(File.join(@out_dir, Logic::MANIFEST), JSON.pretty_generate(manifest))
      @rows = rows
      @rendered = @objects.size
    end

    def finish!
      cleanup!
      @finished = true
    end

    # Pune la loc stilul, optiunile de randare si camera; sterge temporarele.
    def cleanup!
      return unless @started && !@cleaned
      @cleaned = true
      @scene.restore!
      SCHmiExport.apply_ro(@ro, @savedRo) if @savedRo
      @styles.selected_style = @origStyle if @origStyle && @styles.selected_style != @origStyle
      SCHmiExport.restore_camera(@view, @savedCam) if @savedCam
      FileUtils.rm_rf(@tmp) if @tmp
      @targets.each { |t| t[:renders] = nil; t[:coverage] = nil }
      @maskBase = nil
      @maskObj = nil
    end
  end
end
