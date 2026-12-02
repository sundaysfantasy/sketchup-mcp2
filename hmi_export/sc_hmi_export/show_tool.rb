module SCHmiExport
  # "Arata dinamicele": deseneaza peste viewport un chenar in jurul fiecarui
  # obiect dinamic vizibil, cu numele si tipul. Nu schimba nimic in model.
  # Iesire cu Esc (sau alegand alt tool).
  class ShowTool
    PALETTE = ["#2e86de", "#10ac84", "#f39c12", "#8e44ad", "#16a085", "#d35400", "#c0399f", "#2c3e50"].freeze
    BAD_COLOR = "#ff0000" # fara nume sau nume duplicat

    def initialize(items)
      @items = items
    end

    def activate
      bad = @items.count { |i| i[:bad] }
      Sketchup.status_text = "HMI: #{@items.size} obiecte dinamice vizibile" \
                             "#{bad > 0 ? ", #{bad} cu probleme (rosu: fara nume sau nume duplicat)" : ''}. Esc = iesire."
      Sketchup.active_model.active_view.invalidate
    end

    def deactivate(view)
      Sketchup.status_text = ""
      view.invalidate
    end

    def resume(view)
      view.invalidate
    end

    def onCancel(_reason, _view)
      Sketchup.active_model.select_tool(nil)
    end

    def onKeyDown(key, _repeat, _flags, _view)
      Sketchup.active_model.select_tool(nil) if key == 27
      false
    end

    def getExtents
      bb = Geom::BoundingBox.new
      @items.each { |i| i[:corners].each { |p| bb.add(p) } }
      bb
    end

    def draw(view)
      cam = view.camera
      dir = cam.direction
      @items.each do |it|
        # sare obiectele din spatele camerei
        next if it[:corners].all? { |p| (p - cam.eye).dot(dir) <= 0 }
        pts = it[:corners].map { |p| view.screen_coords(p) }
        x0, x1 = pts.map(&:x).minmax
        y0, y1 = pts.map(&:y).minmax
        rect = [[x0, y0], [x1, y0], [x1, y1], [x0, y1]].map { |x, y| Geom::Point3d.new(x, y, 0) }
        view.drawing_color = Sketchup::Color.new(it[:color])
        view.line_width = it[:bad] ? 3 : 2
        view.line_stipple = ""
        view.draw2d(GL_LINE_LOOP, rect)
        view.draw_text(Geom::Point3d.new(x0, y0 - 16, 0), "#{it[:name]} (#{it[:tip]})",
                       color: Sketchup::Color.new(it[:color]), size: 11, bold: it[:bad])
      end
    end
  end
end
