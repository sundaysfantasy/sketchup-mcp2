require 'sketchup'
require 'extensions'

module SCHmiExport
  unless file_loaded?(__FILE__)
    ext = SketchupExtension.new('HMI Export', 'sc_hmi_export/main')
    ext.description = 'Export PNG pentru ecrane HMI 3D (EasyBuilder): marcare Dinamic/Static, scena de export, export complet sau selectie'
    ext.version     = '0.9.0'
    ext.copyright   = '2026'
    ext.creator     = 'Smart Controls Engineering'

    Sketchup.register_extension(ext, true)

    file_loaded(__FILE__)
  end
end
