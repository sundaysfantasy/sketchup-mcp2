module SCHmiExport
  # Vizibilitatea dupa o scena (Page): tag-uri, foldere de tag-uri si obiecte
  # ascunse, citite din scena, nu din starea curenta a modelului.
  class SceneView
    attr_reader :page

    # Scena de export: trebuie sa existe si sa aiba salvate tag-urile.
    def self.for_export(model, name)
      page = model.pages[name]
      raise "Scena '#{name}' nu exista in model. Alege scena de export in Setari." unless page
      unless page.use_hidden_layers?
        raise "Scena '#{name}' nu are salvate tag-urile vizibile (e salvata doar cu camera). " \
              "Resalveaz-o cu tag-urile: Scenes -> bifa 'Visible Tags' -> Update."
      end
      new(model, page)
    end

    def initialize(model, page)
      @model = model
      @page = page
      @listed = page.layers.to_a
      @hiddenFolders = page.respond_to?(:layer_folders) ? page.layer_folders.to_a : []
      @useObjects = page.respond_to?(:use_hidden_objects?) && page.use_hidden_objects?
      @changes = []
    end

    def name
      @page.name
    end

    def layer_visible?(layer)
      return true if layer.nil?
      vis = Logic.layer_visible_in_page(@listed.any? { |l| l.equal?(layer) }, SCHmiExport.hidden_by_default?(layer))
      vis && folder_visible?(SCHmiExport.layer_folder(layer))
    end

    def folder_visible?(folder)
      return true if folder.nil?
      return false if @hiddenFolders.any? { |f| f.equal?(folder) }
      folder_visible?(SCHmiExport.parent_folder(folder))
    end

    def element_visible?(e)
      @useObjects ? @page.get_drawingelement_visibility(e) : !e.hidden?
    end

    # Obiectul si toti parintii: vizibili si pe tag-uri vizibile.
    def path_visible?(path)
      path.all? { |i| element_visible?(i) && layer_visible?(i.layer) }
    end

    # Pune modelul in starea scenei (tag-uri, foldere, obiecte ascunse) si tine
    # minte ce a schimbat. restore! pune totul la loc.
    def apply!
      @model.layers.each do |l|
        set(l, :visible?, :visible=, layer_visible_own?(l))
      end
      SCHmiExport.all_folders(@model).each do |f|
        set(f, :visible?, :visible=, !@hiddenFolders.any? { |h| h.equal?(f) })
      end
      if @useObjects
        @instances ||= SCHmiExport.find_all(@model.entities).map { |o| o[:inst] }.uniq
        @instances.each { |i| set(i, :hidden?, :hidden=, !@page.get_drawingelement_visibility(i)) }
      end
      self
    end

    def restore!
      @changes.reverse_each do |obj, getter, setter, old|
        obj.send(setter, old) if obj.valid? && obj.send(getter) != old
      end
      @changes = []
    end

    private

    def layer_visible_own?(layer)
      Logic.layer_visible_in_page(@listed.any? { |l| l.equal?(layer) }, SCHmiExport.hidden_by_default?(layer))
    end

    def set(obj, getter, setter, value)
      old = obj.send(getter)
      return if old == value
      @changes << [obj, getter, setter, old]
      obj.send(setter, value)
    end
  end

  # Vizibilitatea din vederea curenta (pentru "Arata dinamicele" si selectie).
  class CurrentView
    def layer_visible?(layer)
      return true if layer.nil?
      layer.visible? && folder_visible?(SCHmiExport.layer_folder(layer))
    end

    def folder_visible?(folder)
      return true if folder.nil?
      folder.visible? && folder_visible?(SCHmiExport.parent_folder(folder))
    end

    def path_visible?(path)
      path.all? { |i| !i.hidden? && layer_visible?(i.layer) }
    end
  end

  def self.hidden_by_default?(layer)
    flag = defined?(Sketchup::Layer::LAYER_HIDDEN_BY_DEFAULT) ? Sketchup::Layer::LAYER_HIDDEN_BY_DEFAULT : 0
    layer.respond_to?(:page_behavior) && (layer.page_behavior & flag) != 0
  end

  def self.layer_folder(layer)
    layer.respond_to?(:folder) ? layer.folder : nil
  end

  def self.parent_folder(folder)
    folder.respond_to?(:folder) ? folder.folder : nil
  end

  # Toate folderele de tag-uri (SketchUp 2021+), recursiv.
  def self.all_folders(model)
    out = []
    walk = lambda do |list|
      list.each do |f|
        out << f
        walk.call(f.folders) if f.respond_to?(:folders)
      end
    end
    walk.call(model.layers.folders) if model.layers.respond_to?(:folders)
    out
  end
end
