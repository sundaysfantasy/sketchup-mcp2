require 'sketchup'
require 'extensions'

module SCHmiExport
  unless file_loaded?(__FILE__)
    ext = SketchupExtension.new('HMI Export', 'sc_hmi_export/main')
    ext.description = 'Export PNG pentru ecrane HMI 3D (EasyBuilder): fundal + stari pe obiect, lista de obiecte, export partial'
    ext.version     = '0.8.2'
    ext.copyright   = '2026'
    ext.creator     = 'Smart Controls Engineering'

    Sketchup.register_extension(ext, true)

    file_loaded(__FILE__)
  end
end
