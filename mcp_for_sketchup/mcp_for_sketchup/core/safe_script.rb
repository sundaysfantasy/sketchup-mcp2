# mcp_for_sketchup/mcp_for_sketchup/core/safe_script.rb
#
# Verificarea statica pentru run_script: Ruby obisnuit, dar doar cu metodele si
# constantele din listele de mai jos. Codul e parsat cu Ripper inainte de
# rulare; orice nod, metoda sau constanta necunoscuta inseamna refuz (lista
# alba, nu lista neagra).
#
# Ce garanteaza, prin constructie:
# - fara fisiere / retea / procese: File, IO, Dir, Kernel, Process, ObjectSpace,
#   UI, Sketchup (modulul) nu sunt constante permise, iar numele de metode care
#   ating disc sau procese (open, system, save, export, load, require,
#   write_image, add_image, texture= ...) nu sunt in lista;
# - fara apel dinamic de metode: send / public_send / __send__ / method /
#   instance_eval / define_method / const_get ... nu sunt in lista, iar &bloc
#   accepta doar un simbol literal din lista (altfel &:send ar ocoli verificarea);
# - fara stare persistenta: def, class, module, constante noi, variabile $global,
#   @instanta si @@clasa sunt refuzate, la fel add_observer.
# Ce NU garanteaza: un apel permis poate modifica modelul (de aceea totul ruleaza
# intr-o singura operatie Undo) si o bucla lunga e oprita doar de limita de timp.
require "ripper"
require "set"

module MCPforSketchUp
  module Core
    module SafeScript
      class Rejected < StandardError; end

      ALLOWED_CONSTANTS = Set.new(%w[
        Geom Geom::Point3d Geom::Vector3d Geom::Transformation Geom::BoundingBox
        Geom::PolygonMesh Geom::Point2d Geom::Vector2d
        Sketchup::Face Sketchup::Edge Sketchup::Group Sketchup::ComponentInstance
        Sketchup::ComponentDefinition Sketchup::Vertex Sketchup::Loop Sketchup::Curve
        Sketchup::ArcCurve Sketchup::Material Sketchup::Layer Sketchup::Color
        Sketchup::ConstructionLine Sketchup::ConstructionPoint Sketchup::Text
        Sketchup::Drawingelement Sketchup::Entity Sketchup::Entities Sketchup::Edge
        Sketchup::Camera Sketchup::Page Sketchup::Style Sketchup::Styles
        Length X_AXIS Y_AXIS Z_AXIS ORIGIN IDENTITY
        Math Math::PI Math::E Float Float::INFINITY Integer Numeric Array Hash String
        StandardError ArgumentError RuntimeError TypeError
      ]).freeze

      # Operatori si apeluri implicite (a + b, a[i], a[i] = v, !a, -a ...).
      ALLOWED_OPERATORS = Set.new(%w[
        + - * / % ** == != < > <= >= <=> === =~ !~ ! & | ^ << >> ~ +@ -@
        [] []= && || and or not
      ]).freeze

      ALLOWED_METHODS = Set.new(%w[
        new call lambda proc loop raise puts p format sprintf Integer Float Array

        each each_with_index each_with_object each_index each_pair each_slice
        each_cons map map! collect flat_map select select! filter filter_map reject
        reject! find detect find_index find_all grep grep_v partition group_by
        chunk_while slice_when count size length first last take drop take_while
        drop_while min max minmax min_by max_by sort sort! sort_by sort_by! sum zip
        product flatten compact compact! uniq uniq! include? member? any? all?
        none? one? empty? tally cycle reverse reverse_each rotate push pop shift
        unshift insert concat index rindex keys values fetch key?
        has_key? value? dig merge merge! to_h to_a to_s to_i to_f to_r inspect join
        split strip lstrip rstrip chomp upcase downcase capitalize start_with?
        end_with? sub gsub tr center ljust rjust times upto downto step between?
        clamp zero? positive? negative? odd? even? nonzero? abs round floor ceil
        truncate divmod fdiv div modulo remainder sqrt sin cos tan asin acos atan
        atan2 hypot log log10 exp cbrt dup clone frozen? nil? is_a?
        kind_of? instance_of? respond_to? then tap itself equal? eql? hash
        slice slice! fill clear delete_at delete_if keep_if values_at assoc
        each_char chars bytes lines ord chr center succ pred

        mm cm m inch feet yard km to_mm to_cm to_m to_inch to_feet degrees radians
        to_l

        entities active_entities definitions materials layers selection pages
        rendering_options shadow_info active_view camera camera= zoom_extents
        invalidate refresh title bounds active_path active_layer active_layer=

        eye target up direction set perspective? perspective= fov fov= height=
        focal_length focal_length= aspect_ratio aspect_ratio= is_2d? vpwidth
        vpheight center screen_coords pickray field_of_view field_of_view=
        selected_page selected_page= update use_camera? use_camera= transition_time=
        delay_time= label

        styles selected_style selected_style= active_style active_style_changed
        update_selected_style purge_unused use_style? use_style= use_rendering_options?
        use_rendering_options= use_shadow_info? use_shadow_info= use_hidden_layers?
        use_hidden_layers= use_section_planes? use_section_planes= use_axes? use_axes=

        ents sel

        add add_face add_line add_edges add_circle add_arc add_ngon add_curve
        add_group add_instance add_cpoint add_cline add_text add_faces_from_mesh
        fill_from_mesh add_point add_polygon add_dimension_linear
        pushpull followme reverse! erase! erase_entities transform! transform_entities
        transformation transformation= move! explode make_unique copy definition
        definition= instances count_instances count_used_instances group? image?
        name name= description description= layer layer= material material=
        back_material back_material= color color= alpha alpha= display_name
        hidden hidden? hidden= visible? visible= soft soft= smooth smooth= casts_shadows=
        receives_shadows= locked? locked= entityID persistent_id typename valid?
        deleted? parent model remove toggle

        vertices edges faces loops outer_loop normal plane area classify_point
        get_UVHelper mesh position start end other_vertex used_by? common_face
        reversed_in? find_faces split curve radius center xaxis yaxis zaxis
        start_angle end_angle angle arc_curve? edges_at? all_connected line
        each_edge first_edge last_edge to_component polygons points point_at
        count_points count_polygons glued_to insertion_point transform_by_vectors
        zoom delete rand

        union subtract intersect trim outer_shell manifold? volume intersect_with
        split

        origin x y z x= y= z= distance distance_to_line distance_to_plane
        project_to_line project_to_plane offset offset! vector_to cross dot
        normalize normalize! unitvector? angle_between parallel? perpendicular?
        samedirection? transform inverse invert! identity? translation rotation
        scaling axes interpolate xscale yscale zscale set! length length= on_line?
        on_plane? valid? to_a min max width height depth corner diagonal contains?
        empty? add intersect_line_line intersect_line_plane intersect_plane_plane
        closest_points point_in_polygon_2D fit_plane_to_points linear_combination
        raytest

        set_attribute get_attribute delete_attribute attribute_dictionary
        attribute_dictionaries

        red green blue to_i rgb
      ]).freeze

      # Tipuri de noduri Ripper acceptate; orice alt tip e refuzat.
      ALLOWED_NODES = Set.new(%i[
        program stmts_add stmts_new void_stmt assign massign mlhs mlhs_add
        mlhs_add_star mlhs_new mlhs_paren mlhs_add_post opassign var_field var_ref
        vcall fcall call command command_call method_add_arg method_add_block
        arg_paren args_add args_new args_add_block args_add_star bare_assoc_hash
        hash assoc_new assoclist_from_args assoc_splat array words word qwords
        qsymbols symbols words_add word_add word_new qwords_add qsymbols_add
        string_literal string_content string_add string_embexpr string_concat
        symbol_literal symbol dyna_symbol regexp_literal regexp_add regexp_new
        binary unary paren if if_mod unless unless_mod elsif else ifop while
        while_mod until until_mod for case when begin bodystmt rescue rescue_mod
        ensure return return0 break next brace_block do_block block_var params
        lambda aref aref_field field const_ref const_path_ref top_const_ref
        dot2 dot3 excessed_comma rest_param kwrest_param blockarg mrhs_new
        mrhs_add mrhs_add_star mrhs_new_from_args args_forward retry
      ]).freeze

      FORBIDDEN_NODES = {
        xstring_literal: "comenzi de sistem (`...`)", def: "def", defs: "def",
        class: "class", module: "module", sclass: "class << obj", alias: "alias",
        var_alias: "alias", undef: "undef", defined: "defined?", super: "super",
        zsuper: "super", yield: "yield", yield0: "yield", BEGIN: "BEGIN",
        END: "END", const_path_field: "constante noi", top_const_field: "constante noi",
        case_in: "pattern matching", in: "pattern matching", redo: "redo",
      }.freeze

      MAX_CODE = 100_000

      # Intoarce nil daca e acceptat; ridica Rejected cu motivul altfel.
      def self.check!(code)
        raise Rejected, "cod gol" if code.nil? || code.strip.empty?
        raise Rejected, "cod prea lung (max #{MAX_CODE} caractere)" if code.size > MAX_CODE
        tree = Ripper.sexp(code)
        raise Rejected, "eroare de sintaxa" if tree.nil?
        walk(tree)
        nil
      end

      def self.reject(what, pos = nil)
        where = pos.is_a?(Array) ? " (linia #{pos[0]})" : ""
        raise Rejected, "#{what}#{where}"
      end

      def self.token_name(tok)
        return "call" if tok == :call
        return tok.to_s if tok.is_a?(Symbol)
        return tok[1] if tok.is_a?(Array) && tok[0].is_a?(Symbol) && tok[0].to_s.start_with?("@")
        nil
      end

      def self.token_pos(tok)
        tok.is_a?(Array) ? tok[2] : nil
      end

      def self.check_method(tok)
        name = token_name(tok)
        reject("apel de metoda necunoscut") if name.nil?
        return if ALLOWED_METHODS.include?(name) || ALLOWED_OPERATORS.include?(name)
        reject("metoda nepermisa: #{name}", token_pos(tok))
      end

      # Numele complet al unei constante (Geom::Point3d) sau nil daca nu e literal.
      def self.const_path(node)
        case node[0]
        when :var_ref, :const_ref, :top_const_ref
          tok = node[1]
          tok[0] == :@const ? tok[1] : nil
        when :const_path_ref
          outer = const_path(node[1])
          outer && node[2][0] == :@const ? "#{outer}::#{node[2][1]}" : nil
        end
      end

      def self.check_const(node)
        path = const_path(node)
        pos = node.flatten.find { |x| x.is_a?(Array) } # nu conteaza, doar pentru mesaj
        reject("constanta nepermisa: #{path || '?'}", pos) unless path && ALLOWED_CONSTANTS.include?(path)
      end

      def self.walk(node)
        return unless node.is_a?(Array)
        head = node[0]
        unless head.is_a?(Symbol)
          node.each { |child| walk(child) }
          return
        end
        name = head.to_s
        if name.start_with?("@")
          case head
          when :@gvar, :@backref, :@nth_ref then reject("variabile globale ($...)", node[2])
          when :@ivar then reject("variabile @instanta", node[2])
          when :@cvar then reject("variabile @@clasa", node[2])
          end
          return
        end
        reject("nepermis: #{FORBIDDEN_NODES[head]}") if FORBIDDEN_NODES.key?(head)
        reject("constructie nesuportata: #{head}") unless ALLOWED_NODES.include?(head)

        case head
        when :call
          walk(node[1])
          check_method(node[3]) unless node[3] == :call
          return
        when :command_call
          walk(node[1])
          check_method(node[3])
          walk(node[4])
          return
        when :fcall, :vcall
          check_method(node[1])
          return
        when :command
          check_method(node[1])
          walk(node[2])
          return
        when :field
          name = token_name(node[3])
          reject("atribuire necunoscuta") if name.nil?
          check_method([:@ident, "#{name}=", token_pos(node[3])])
          walk(node[1])
          return
        when :aref
          check_method([:@op, "[]", nil])
        when :aref_field
          check_method([:@op, "[]=", nil])
        when :binary
          check_method([:@op, node[2].to_s, nil])
          walk(node[1])
          walk(node[3])
          return
        when :unary
          check_method([:@op, node[1].to_s, nil])
          walk(node[2])
          return
        when :opassign
          op = node[2][1].to_s.chomp("=")
          check_method([:@op, op, node[2][2]]) unless %w[|| &&].include?(op)
          target = node[1]
          if target[0] == :field
            n = token_name(target[3])
            check_method([:@ident, n, nil])
          elsif target[0] == :aref_field
            check_method([:@op, "[]", nil])
          end
          walk(target)
          walk(node[3])
          return
        when :var_ref
          if node[1][0] == :@const
            check_const(node)
            return
          end
        when :const_ref, :top_const_ref, :const_path_ref
          check_const(node)
          return
        when :var_field
          tok = node[1]
          if tok.is_a?(Array)
            reject("constante noi", tok[2]) if tok[0] == :@const
            reject("variabile globale ($...)", tok[2]) if tok[0] == :@gvar
            reject("variabile @instanta", tok[2]) if tok[0] == :@ivar
            reject("variabile @@clasa", tok[2]) if tok[0] == :@cvar
          end
          return
        when :args_add_block
          walk(node[1])
          blk = node[2]
          if blk
            ok = blk.is_a?(Array) && blk[0] == :symbol_literal &&
                 blk[1].is_a?(Array) && blk[1][0] == :symbol && blk[1][1][0] == :@ident
            reject("&bloc accepta doar un simbol literal, ex. &:to_s") unless ok
            check_method(blk[1][1])
          end
          return
        when :while, :until
          body = node[2]
          empty = body.is_a?(Array) && body.all? { |s| s.is_a?(Array) && s[0] == :void_stmt }
          reject("bucla #{head} fara corp") if empty
        when :blockarg
          return
        end
        node[1..-1].each { |child| walk(child) }
      end
    end
  end
end
