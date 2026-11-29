require 'fileutils'

module SCHmiExport
  # Exportul impartit in pasi mici. Fiecare pas ruleaza intr-un UI.start_timer
  # separat, ca SketchUp si fereastra sa se poata redesena intre pasi
  # (bara de progres, butonul Opreste).
  class Job
    BLACK = [0, 0, 0].freeze
    WHITE = [255, 255, 255].freeze

    attr_reader :total, :done, :log, :out_dir, :rows

    def initialize(cfg)
      @cfg = cfg
      @model = Sketchup.active_model
      @view = @model.active_view
      @ro = @model.rendering_options
      @width = cfg["latime"]
      @height = cfg["inaltime"]
      @ss = cfg["supersampling"]
      @bigW = @width * @ss
      @bigH = @height * @ss
      @full = [0, 0, @width - 1, @height - 1]
      @out_dir = Logic.output_dir(cfg["folder"], @model.title)
      raise "Folderul trebuie sa fie sub C:\\Claude (ai dat: #{@out_dir})" unless Logic.allowed_output?(@out_dir)

      @targets = SCHmiExport.find_targets(@model.entities, [], [], cfg["prefix"])
      raise "Nu am gasit obiecte cu numele de instanta #{cfg['prefix']}<tip><nr> (ex. #{cfg['prefix']}P01). Se seteaza in Entity Info -> Instance." if @targets.empty?
      tags = @targets.map { |t| t[:tag] }
      dups = tags.select { |t| tags.count(t) > 1 }.uniq
      raise "Nume HMI duplicate: #{dups.join(', ')}" unless dups.empty?

      @styles = @model.styles
      @exportStyle = nil
      unless cfg["stil"].empty?
        @exportStyle = @styles[cfg["stil"]]
        raise "Stilul '#{cfg['stil']}' nu exista in model" unless @exportStyle
      end

      @log = []
      @rows = []
      @steps = build_steps
      @total = @steps.size
      @done = 0
      @started = false
      @finished = false
    end

    def finished?
      @finished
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
      steps = [{ kind: :bg_render, args: [], label: "Fundal: randare" },
               { kind: :bg_process, args: [], label: "Fundal: calcul transparenta" }]
      @targets.each do |t|
        Logic.states_for(t[:type], @cfg["stari"]).each do |state, color|
          steps << { kind: :obj_render, args: [t, state, color], label: "#{t[:tag]} #{state}: randare" }
          steps << { kind: :obj_process, args: [t, state], label: "#{t[:tag]} #{state}: decupare" }
        end
        steps << { kind: :obj_write, args: [t], label: "#{t[:tag]}: scriere PNG" }
      end
      steps << { kind: :write_csv, args: [], label: "pozitii.csv" }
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
      page = @model.pages[@cfg["scena"]]
      if page
        @exportCam = SCHmiExport.save_camera_of(page.camera)
      else
        @exportCam = @savedCam
        @log << "Scena '#{@cfg['scena']}' nu exista; am folosit camera curenta."
      end
    end

    # Camera se pune la fiecare randare: intre pasi se poate misca vederea.
    def use_export_camera
      SCHmiExport.restore_camera(@view, @exportCam)
    end

    def hide_targets
      @targets.each { |t| t[:inst].hidden = true }
    end

    def bg_render
      use_export_camera
      if @cfg["fundal_transparent"]
        @bgPair = SCHmiExport.render_cutout(@model, @view, @ro, @savedRo, File.join(@tmp, "BG"), @bigW, @bigH, "HMI fundal") { hide_targets }
      else
        file = File.join(@tmp, "BG_big.bmp")
        @model.start_operation("HMI fundal", true)
        begin
          hide_targets
          SCHmiExport.write(@view, file, @bigW, @bigH)
        ensure
          @model.abort_operation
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
      base = File.join(@tmp, Logic.safe_file_name("#{t[:tag]}_#{state}"))
      @pair = SCHmiExport.render_cutout(@model, @view, @ro, @savedRo, base, @bigW, @bigH, "HMI #{t[:tag]} #{state}") do
        SCHmiExport.hide_others(@model, t[:path])
        SCHmiExport.paint(@model, t[:inst], color) if color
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

    def obj_write(t)
      box = t[:box]
      if box.nil?
        @log << "#{t[:tag]}: nu se vede in cadru, sarit."
        return
      end
      @log << "#{t[:tag]}: obiectul ocupa tot cadrul; probabil fundalul nu s-a putut elimina." if box == @full
      w = box[2] - box[0] + 1
      h = box[3] - box[1] + 1
      t[:renders].each do |state, (rb, rw)|
        name = "#{Logic.safe_file_name("#{t[:tag]}_#{state}")}.png"
        File.binwrite(File.join(@out_dir, name), Logic.encode_png(w, h, Logic.compose_rgba(rb, rw, box)))
        @rows << { tag: t[:tag], state: state, file: name, x: box[0], y: box[1], w: w, h: h }
      end
      t[:renders] = nil
    end

    def write_csv
      File.write(File.join(@out_dir, "pozitii.csv"), Logic.csv_lines(@rows).join("\r\n") + "\r\n")
    end

    def finish!
      cleanup!
      @finished = true
    end

    # Pune la loc stilul, optiunile de randare si camera; sterge temporarele.
    def cleanup!
      return unless @started && !@cleaned
      @cleaned = true
      SCHmiExport.apply_ro(@ro, @savedRo) if @savedRo
      @styles.selected_style = @origStyle if @origStyle && @styles.selected_style != @origStyle
      SCHmiExport.restore_camera(@view, @savedCam) if @savedCam
      FileUtils.rm_rf(@tmp) if @tmp
      @targets.each { |t| t[:renders] = nil }
    end
  end
end
