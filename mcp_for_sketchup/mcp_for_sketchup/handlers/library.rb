# mcp_for_sketchup/mcp_for_sketchup/handlers/library.rb
#
# insert_component: incarca un .skp ca definitie de componenta si il plaseaza
# in model. Citeste doar fisiere .skp de sub C:\Claude (dupa rezolvarea
# legaturilor simbolice), deci nu poate atinge alte foldere.
module MCPforSketchUp
  module Handlers
    module Library
      V = MCPforSketchUp::Helpers::Validation
      E = MCPforSketchUp::Helpers::Entities
      U = MCPforSketchUp::Helpers::Units
      O = MCPforSketchUp::Helpers::Operation
      F = MCPforSketchUp::Helpers::Frames
      SE = MCPforSketchUp::Core::StructuredError

      ROOT = "C:/Claude"

      # Radacina permisa; metoda separata ca testele sa o poata inlocui.
      def self.root
        ROOT
      end

      def self.normalize(path)
        path.to_s.strip.tr("\\", "/").sub(%r{/+\z}, "")
      end

      def self.under_root?(path, root)
        p = normalize(path).downcase
        r = normalize(root).downcase
        p.start_with?(r + "/")
      end

      # Calea verificata, sau StructuredError -32602 cu motivul.
      def self.resolve_path!(raw, root = self.root)
        path = normalize(raw)
        raise SE.new(-32602, "path is empty") if path.empty?
        raise SE.new(-32602, "path must be absolute and under #{root}, got #{raw}") if path.start_with?("//")
        raise SE.new(-32602, "path must not contain '..'") if path.split("/").include?("..")
        raise SE.new(-32602, "only .skp files can be inserted, got #{File.basename(path)}") unless path.downcase.end_with?(".skp")
        raise SE.new(-32602, "path must be under #{root}, got #{raw}") unless under_root?(path, root)
        raise SE.new(-32602, "file not found: #{raw}") unless File.file?(path)
        real = File.realpath(path)
        raise SE.new(-32602, "path resolves outside #{root} (link): #{raw}") unless under_root?(real, root)
        real
      end

      def self.insert_component(params)
        path = resolve_path!(V.require_string(params, "path"))
        pos_mm = V.optional_coords3(params, "position") || [0, 0, 0]
        rot_deg = V.optional_number(params, "rotation_z", 0.0)
        name = V.optional_string(params, "name")

        model = E.active_model!
        F.require_open_path_unshared!(model)
        O.run(model, "Insert Component (#{File.basename(path, '.*')})") do
          definition = model.definitions.load(path)
          raise SE.new(-32603, "SketchUp could not load #{path}") unless definition
          world = Geom::Transformation.translation(Geom::Point3d.new(*pos_mm.map { |v| U.mm_to_inch(v) })) *
                  Geom::Transformation.rotation(ORIGIN, Z_AXIS, rot_deg.degrees)
          # In un grup deschis pentru editare, active_entities e in coordonatele lui.
          local = model.edit_transform.inverse * world
          inst = model.active_entities.add_instance(definition, local)
          inst.name = name if name
          {
            "id" => inst.entityID,
            "name" => inst.name,
            "type" => "component",
            "definition" => definition.name,
            "bbox_mm" => F.world_bbox_mm(inst),
          }
        end
      end
    end
  end
end
