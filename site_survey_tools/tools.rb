# encoding: UTF-8
# frozen_string_literal: true

# Interactive viewport tools. Heights shown and typed are in metres.
module SiteSurveyTools
  module Tools
    PICK_PIXELS = 12

    # Text size options. SketchUp 2025 replaced the platform-dependent :size.
    def self.text_style(color, points, bold)
      @size_key ||= Sketchup.version.to_i >= 25 ? :point_size : :size
      { color: color, bold: bold, @size_key => points }
    end

    # Whether a pick path leads into the text of a property line or lot, or into a
    # coordinate label. Letters have edges and faces too, but nobody means those.
    def self.text?(path)
      owner = path.index { |e| e.is_a?(Sketchup::Group) && e.get_attribute(Builder::DICT, 'kind') == 'property_line' }
      return true if owner && path[owner + 1].is_a?(Sketchup::Group)
      tag = Looks::DEFAULTS['text_tag'] # text that was taken out of its line
      path.any? { |e| Labels.label?(e) || (e.respond_to?(:layer) && e.layer && e.layer.name == tag) }
    end

    def self.metres(inches)
      inches.to_f / Builder::M
    end

    # Click on the ground to place points, type their heights, press Enter.
    class PlacePoints
      attr_reader :points

      def initialize(options)
        @options = options
        @points = []
        @elevation = Builder.origin_z # height 0 in the model
        @ip = Sketchup::InputPoint.new
      end

      def activate
        Dialog.tool_changed('place_points')
        update_status
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def resume(view)
        update_status
        view.invalidate
      end

      def update_status
        Sketchup.status_text = "Click to place points (#{@points.size}). Type a height in metres for " \
                               'the last point. Enter: create the toposolid. Esc: remove last point.'
        Sketchup.vcb_label = 'Height (m)'
        Sketchup.vcb_value = format('%.3f', @elevation)
      end

      def enableVCB?
        true
      end

      def onMouseMove(_flags, x, y, view)
        @ip.pick(view, x, y)
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        @ip.pick(view, x, y)
        add_point(@ip.position)
        view.invalidate
      end

      # New points take the height typed last.
      def add_point(position)
        return if @points.any? { |p| Math.hypot(p.x - position.x, p.y - position.y) < 2.0 }
        @points << Geom::Point3d.new(position.x, position.y, Builder.height_of(@elevation))
        update_status
      end

      def onUserText(text, view)
        value = SurveyMath.number(text.to_s.strip.sub(/\s*m\z/i, ''))
        unless value
          UI.beep
          return
        end
        @elevation = value
        last = @points.last
        @points[-1] = Geom::Point3d.new(last.x, last.y, Builder.height_of(value)) if last
        update_status
        view.invalidate
      end

      def onReturn(view)
        finish(view)
      end

      def finish(view)
        if @points.size < 3
          UI.messagebox('Place at least 3 points first.')
          return
        end
        survey = @points.map { |p| Builder.to_survey(p) }
        info = Builder.operation('Create Toposolid') { Builder.toposolid(survey, nil, @options) }
        model = view.model
        model.selection.clear
        model.selection.add(info['group'])
        model.select_tool(nil)
      rescue ArgumentError => e
        UI.messagebox(e.message)
      end

      def onCancel(_reason, view)
        if @points.empty?
          view.model.select_tool(nil)
        else
          @points.pop
          update_status
          view.invalidate
        end
      end

      def getExtents
        box = Geom::BoundingBox.new
        @points.each { |p| box.add(p) }
        box
      end

      def draw(view)
        @ip.draw(view) if @ip.valid?
        return if @points.empty?
        view.draw_points(@points, 10, 2, 'red')
        @points.each do |p|
          view.draw_text(view.screen_coords(p), format('  %.2f', Builder.elevation_of(p.z)))
        end
      end
    end

    # Revit-style point editing of a toposolid. A click only selects; heights
    # change by typing, by dragging (snapped to a step) or with the arrow keys.
    class EditPoints
      MODES = { 'move' => 'Select and move points', 'add' => 'Add points', 'delete' => 'Delete points' }.freeze
      LABEL_ALL = 150      # with more points than this, only label those near the cursor
      LABEL_PIXELS = 110

      class << self
        attr_accessor :active # the tool in use, so the dialog can talk to it
      end

      attr_reader :mode, :radius, :step, :selected

      def initialize(group, mode = 'move', radius = 0.0, step = 0.05, labels = true)
        @group = group
        @mode = MODES.key?(mode) ? mode : 'move'
        configure(radius, step, labels)
        @ip = Sketchup::InputPoint.new
        @cursor = nil
        reset_state
      end

      def configure(radius, step, labels)
        @radius = [radius.to_f, 0.0].max
        @step = [step.to_f, 0.0].max
        @labels = labels != false
      end

      def reset_state
        @hover = nil    # point under the cursor
        @selected = []  # selected points
        @drag = nil     # mouse press on a point: { index, x, y, moving }
        @preview = nil  # height change (model inches) while dragging
      end

      def activate
        EditPoints.active = self
        tell_mode
        update_status
        notify
        Sketchup.active_model.active_view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        EditPoints.active = nil if EditPoints.active == self
        @selected = []
        notify
        view.invalidate
      end

      def resume(view)
        update_status
        view.invalidate
      end

      def tell_mode
        Dialog.tool_changed('edit_points', @mode)
      end

      def enableVCB?
        true
      end

      def update_status
        hint = {
          'move' => 'Click a point (Ctrl+click for more), then type its height (12.500, +0.050, -0.050), ' \
                    'drag it, or press the Up/Down arrows.',
          'add' => 'Click on the surface to add a point, then type its height.',
          'delete' => 'Click an inside point to delete it.'
        }[@mode]
        soft = @radius > 0 ? " Soft radius #{@radius} m." : ''
        Sketchup.status_text = "#{hint}#{soft} Right-click for options."
        Sketchup.vcb_label = 'Elevation (m)'
        Sketchup.vcb_value = selection_elevation.to_s
      end

      def mode=(value)
        @mode = value
        tell_mode
        reset_state
        changed
      end

      # --- data ----------------------------------------------------------------

      def data
        text = @group.get_attribute(Builder::DICT, 'topo')
        if text != @text
          # Changed from outside the tool, for example by Undo.
          reset_state if @text
          @text = text
          @data = Builder.topo_data(@group)
          @world = nil
        end
        @data
      end

      def world_points
        points = data['points']
        tr = @group.transformation
        if @world.nil? || @world_tr != tr.to_a
          @world_tr = tr.to_a
          @world = points.map do |p|
            Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, p[2] * Builder::M).transform(tr)
          end
        end
        @world
      end

      def local_metres(point)
        p = point.transform(@group.transformation.inverse)
        [Tools.metres(p.x), Tools.metres(p.y), Tools.metres(p.z)]
      end

      # Local height that puts point index at a height given in model inches.
      def local_height(index, world_z)
        p = world_points[index]
        local_metres(Geom::Point3d.new(p.x, p.y, world_z))[2]
      end

      def elevation(index)
        Builder.elevation_of(world_points[index].z)
      end

      # The shared elevation of the selected points, formatted, or nil.
      def selection_elevation
        values = @selected.map { |i| format('%.3f', elevation(i)) }.uniq
        values.size == 1 ? values.first : nil
      end

      # What the dialog shows about the selection.
      def selection_info
        info = { 'count' => @selected.size, 'z' => selection_elevation }
        if @selected.size == 1
          e, n, = Builder.to_survey(world_points[@selected.first])
          info['e'] = format('%.3f', e)
          info['n'] = format('%.3f', n)
        end
        info
      end

      def notify
        return unless defined?(SiteSurveyTools::Dialog) && Dialog.respond_to?(:selection_changed)
        Dialog.selection_changed(@group.valid? ? selection_info : { 'count' => 0 })
      end

      def changed
        update_status
        notify
        Sketchup.active_model.active_view.invalidate
      end

      def nearest(view, x, y)
        best = nil
        best_d = PICK_PIXELS
        world_points.each_with_index do |p, i|
          s = view.screen_coords(p)
          d = Math.hypot(s.x - x, s.y - y)
          if d < best_d
            best = i
            best_d = d
          end
        end
        best
      end

      def select(index, add = false)
        if add
          @selected.include?(index) ? @selected.delete(index) : @selected << index
        else
          @selected = [index]
        end
        changed
      end

      def clear_selection
        @selected = []
        changed
      end

      # --- edits ---------------------------------------------------------------

      def commit(new_data, label)
        Builder.operation(label) { Builder.render_topo(@group, new_data) }
        @text = @group.get_attribute(Builder::DICT, 'topo')
        @data = Builder.topo_data(@group)
        @world = nil
      end

      # Gives each listed point a new height in model inches.
      def set_world_heights(targets)
        heights = {}
        targets.each { |i, z| heights[i] = local_height(i, z) }
        commit(TopoEdit.set_heights(data, heights, @radius), 'Move Topo Points')
        changed
      end

      def set_height(index, world_z)
        @selected = [index] unless @selected.include?(index)
        set_world_heights(index => world_z)
      end

      # Sets every selected point to an elevation in metres, or shifts them by it.
      def apply_elevation(value, relative = false)
        raise ArgumentError, 'Click a point first' if @selected.empty?
        targets = {}
        @selected.each { |i| targets[i] = Builder.height_of((relative ? elevation(i) : 0.0) + value) }
        set_world_heights(targets)
      end

      # "12.5" sets the elevation, "+0.05" / "-0.05" shift it, "=-2" sets a negative one.
      def apply_text(text)
        s = text.to_s.strip.sub(/\s*m\z/i, '')
        relative = s.start_with?('+', '-')
        value = SurveyMath.number(s.sub(/\A=/, ''))
        raise ArgumentError, "Not a number: #{text}" unless value
        apply_elevation(value, relative)
      end

      # Exact position of the one selected point, in survey coordinates (metres).
      # Pass nil to keep a coordinate.
      def set_position(east, north, z_text = nil)
        raise ArgumentError, 'Select one point to change its coordinates' unless @selected.size == 1
        index = @selected.first
        e0, n0, = Builder.to_survey(world_points[index])
        east ||= e0
        north ||= n0
        # The dialog shows millimetres, so smaller differences are not a change.
        if (east - e0).abs >= 0.001 || (north - n0).abs >= 0.001
          target = Builder.to_model(east, north, elevation(index))
          x, y, = local_metres(target)
          new_data, new_index = TopoEdit.relocate(data, index, x, y)
          commit(new_data, 'Move Topo Point')
          @selected = [new_index]
          changed
        end
        s = z_text.to_s.strip
        return if s.empty? || s == selection_elevation
        apply_text(s)
      end

      def add_at(position)
        x, y, = local_metres(position)
        new_data, index = TopoEdit.add(data, x, y)
        commit(new_data, 'Add Topo Point')
        @selected = [index]
        changed
      end

      # Adds a point at survey coordinates; on the surface if elevation is nil.
      def add_at_coordinates(east, north, elevation = nil)
        target = Builder.to_model(east, north, elevation || Builder.origin_z)
        x, y, z = local_metres(target)
        new_data, index = TopoEdit.add(data, x, y, elevation ? z : nil)
        commit(new_data, 'Add Topo Point')
        @selected = [index]
        changed
      end

      def delete_at(index)
        commit(TopoEdit.delete(data, index), 'Delete Topo Point')
        reset_state
        changed
      end

      def reset_shape
        commit(TopoEdit.reset(data), 'Reset Topo Shape')
        reset_state
        changed
      end

      def snap(metres)
        @step > 0 ? (metres / @step).round * @step : metres
      end

      def attempt(view)
        yield
      rescue ArgumentError => e
        UI.messagebox(e.message)
      ensure
        view.invalidate
      end

      # --- events --------------------------------------------------------------

      def onMouseMove(flags, x, y, view)
        return view.model.select_tool(nil) unless @group.valid?
        @cursor = [x, y]
        # The button may have been released outside the window.
        @drag = @preview = nil if @drag && flags & MK_LBUTTON == 0
        if @drag
          @drag[:moving] ||= Math.hypot(x - @drag[:x], y - @drag[:y]) > 5
          drag_to(view, x, y) if @drag[:moving]
        else
          @hover = nearest(view, x, y)
          @ip.pick(view, x, y) if @mode == 'add'
        end
        view.invalidate
      end

      def drag_to(view, x, y)
        index = @drag[:index]
        point = world_points[index]
        on_line, = Geom.closest_points([point, Z_AXIS], view.pickray(x, y))
        return unless on_line
        target = snap(Builder.elevation_of(on_line.z))
        @preview = Builder.height_of(target) - point.z
        Sketchup.vcb_value = format('%.3f', target)
      end

      def onLButtonDown(flags, x, y, view)
        return unless @group.valid?
        attempt(view) do
          case @mode
          when 'add'
            @ip.pick(view, x, y)
            add_at(@ip.position)
          when 'delete'
            i = nearest(view, x, y)
            delete_at(i) if i
          else
            index = nearest(view, x, y)
            press(index, flags, x, y, index ? nil : line_under(view, x, y))
          end
        end
      end

      # Positions of the points along the side or crease under the mouse.
      def line_under(view, x, y)
        points = world_points
        ring = TopoEdit.rim_loop(data['triangles'])
        lines = ring.each_index.map { |i| [ring[i - 1], ring[i]] } + (data['lines'] || [])
        best = lines.map do |i, j|
          a, b = [points[i], points[j]].map { |p| view.screen_coords(p) }.map { |s| [s.x.to_f, s.y.to_f] }
          [TopoEdit.to_segment(x, y, a, b), i, j]
        end.min_by(&:first)
        return nil if best.nil? || best[0] > PICK_PIXELS / 2.0
        run = [best[1], best[2]]
        flat = data['points']
        # A straight side can have several points: take all of it.
        2.times do
          loop do
            step = lines.find { |l| l.include?(run.last) && !(l - run).empty? && straight?(flat, run[-2], run.last, (l - run)[0]) }
            break unless step
            run << (step - run)[0]
          end
          run.reverse!
        end
        run
      end

      def straight?(points, a, b, c)
        p, q, r = [a, b, c].map { |i| points[i] }
        TopoEdit.to_segment(q[0], q[1], p, r) < 0.002
      end

      def press(index, flags, x, y, line = nil)
        extend_selection = flags & (COPY_MODIFIER_MASK | CONSTRAIN_MODIFIER_MASK) != 0
        if index.nil? && line
          @selected = extend_selection ? @selected | line : line unless (line - @selected).empty?
          changed
          @drag = { index: line[0], x: x, y: y, moving: false }
          return
        end
        if index.nil?
          clear_selection unless extend_selection
          return
        end
        if extend_selection
          select(index, true)
        elsif !@selected.include?(index)
          select(index)
        end
        @drag = { index: index, x: x, y: y, moving: false } if @selected.include?(index)
      end

      def onLButtonUp(_flags, _x, _y, view)
        drag = @drag
        shift = @preview
        @drag = @preview = nil
        return unless drag && drag[:moving] && shift
        attempt(view) do
          targets = {}
          @selected.each { |i| targets[i] = world_points[i].z + shift }
          set_world_heights(targets)
        end
      end

      def onUserText(text, view)
        return UI.beep unless @group.valid?
        attempt(view) { apply_text(text) }
      end

      # Up and Down arrows nudge the selection by one snap step.
      def onKeyDown(key, _repeat, _flags, view)
        return false unless (key == VK_UP || key == VK_DOWN) && !@selected.empty? && @group.valid?
        amount = @step > 0 ? @step : 0.01
        attempt(view) { apply_elevation(key == VK_UP ? amount : -amount, true) }
        true
      end

      def onCancel(reason, view)
        # Reason 2 is Undo: keep the tool; data notices the change by itself.
        if @drag || reason == 2
          @drag = @preview = nil
        elsif !@selected.empty?
          clear_selection
        else
          view.model.select_tool(nil)
        end
        view.invalidate
      end

      def getMenu(menu)
        MODES.each do |key, title|
          menu.add_item(key == @mode ? "#{title}  (current)" : title) { self.mode = key }
        end
        menu.add_separator
        menu.add_item('Soft radius and snap step...') do
          answer = UI.inputbox(['Soft radius (m), 0 = off', 'Drag snap step (m), 0 = off'],
                               [@radius.to_s, @step.to_s], 'Edit Points')
          if answer
            attempt(Sketchup.active_model.active_view) do
              configure(SurveyMath.field(answer[0], 'Soft radius', 0.0),
                        SurveyMath.field(answer[1], 'Drag snap step', 0.0), @labels)
              changed
            end
          end
        end
        menu.add_item(@labels ? 'Hide elevations' : 'Show elevations') do
          @labels = !@labels
          changed
        end
        menu.add_item('Reset shape') { attempt(Sketchup.active_model.active_view) { reset_shape } }
        menu.add_item('Finish') { Sketchup.active_model.select_tool(nil) }
      end

      def getExtents
        box = Geom::BoundingBox.new
        return box unless @group.valid?
        box.add(@group.bounds)
        if @preview
          @selected.each { |i| box.add(world_points[i].offset(Z_AXIS, @preview)) unless @preview.zero? }
        end
        box
      end

      # --- drawing -------------------------------------------------------------

      def draw(view)
        return unless @group.valid?
        points = world_points
        view.draw_points(points, 7, 2, 'black')
        view.draw_points([points[@hover]], 11, 2, 'orange') if @hover && points[@hover]
        chosen = @selected.map { |i| points[i] }.compact
        view.draw_points(chosen, 11, 2, 'blue') unless chosen.empty?
        draw_labels(view, points)
        @ip.draw(view) if @mode == 'add' && @ip.valid?
        draw_drag(view, chosen) if @preview
      end

      def labelled(view, points)
        shown = @selected + [@hover].compact
        if @labels
          if points.size <= LABEL_ALL
            shown += (0...points.size).to_a
          elsif @cursor
            shown += (0...points.size).select do |i|
              s = view.screen_coords(points[i])
              Math.hypot(s.x - @cursor[0], s.y - @cursor[1]) < LABEL_PIXELS
            end
          end
        end
        shown.uniq
      end

      def draw_labels(view, points)
        labelled(view, points).each do |i|
          next unless points[i]
          strong = @selected.include?(i) || i == @hover
          view.draw_text(view.screen_coords(points[i]), format('  %.3f', Builder.elevation_of(points[i].z)),
                         Tools.text_style(strong ? 'blue' : 'black', strong ? 12 : 8, strong))
        end
      end

      def draw_drag(view, chosen)
        moved = chosen.map { |p| Geom::Point3d.new(p.x, p.y, p.z + @preview) }
        view.drawing_color = 'red'
        view.line_width = 2
        unless @preview.zero?
          view.draw(GL_LINES, chosen.zip(moved).flatten)
        end
        view.draw_points(moved, 11, 2, 'red')
        moved.each do |p|
          text = format('  %.3f (%+.3f)', Builder.elevation_of(p.z), Tools.metres(@preview))
          view.draw_text(view.screen_coords(p), text, Tools.text_style('red', 12, true))
        end
        draw_radius(view, moved.first) if @radius > 0
      end

      def draw_radius(view, center)
        r = @radius * Builder::M
        ring = (0..48).map do |i|
          a = i * Math::PI / 24
          Geom::Point3d.new(center.x + r * Math.cos(a), center.y + r * Math.sin(a), center.z)
        end
        view.drawing_color = 'orange'
        view.draw(GL_LINE_STRIP, ring)
      end
    end

    # Moves the lines between the lots of a subdivision. Only the two lots
    # beside a line change; the total stays the same.
    class MoveDivisions
      class << self
        attr_accessor :active
      end

      attr_reader :lot

      def initialize(group)
        @group = group
        @lot = 0
        @hover = @drag = @preview = nil
        read(Builder.subdivision_of(group))
      end

      def activate
        MoveDivisions.active = self
        Dialog.tool_changed('move_lines')
        changed
      end

      def deactivate(view)
        MoveDivisions.active = nil if MoveDivisions.active == self
        Dialog.lot_changed(nil)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def resume(view)
        update_status
        view.invalidate
      end

      def enableVCB?
        true
      end

      def update_status
        Sketchup.status_text = 'Drag a division line, or click a lot and type its area. Esc to finish.'
        Sketchup.vcb_label = "#{names[@lot]} (sq.m)"
        Sketchup.vcb_value = format('%.2f', areas[@lot])
      end

      def changed
        update_status
        Dialog.lot_changed({ 'name' => names[@lot], 'neighbour' => names[neighbour(@lot)],
                             'area' => format('%.2f', areas[@lot]) })
        Sketchup.active_model.active_view.invalidate
      end

      # --- data ----------------------------------------------------------------

      def read(sub)
        @sub = sub
        @text = @group.get_attribute(Builder::DICT, 'subdivision')
        @options = sub['data']['options'].merge('areas' => sub['data']['areas'])
        parcel = sub['parcel']
        @areas = Subdivide.areas(parcel['points'], parcel['bulges'], @options)
        if sub['lots'].size != @areas.size
          raise ArgumentError, 'Some lots were moved or deleted. Use Update lots to draw them again.'
        end
        @pieces = Subdivide.split(parcel['points'], parcel['bulges'], @options)
        @outlines = @pieces.map { |b| SurveyMath.outline(b['points'], b['bulges'], true) }
        @lot = [@lot, @areas.size - 1].min
      end

      # True while the lots exist. Reads them again if they changed outside the
      # tool, for example by Undo, or were moved.
      def ready?
        return false unless @group.valid?
        text = @group.get_attribute(Builder::DICT, 'subdivision')
        return false unless text
        if text != @text || !Builder.same_place?(@group.transformation, @sub['transformation'])
          @drag = @preview = @hover = nil
          read(Builder.subdivision_of(@group))
        end
        true
      rescue ArgumentError
        false
      end

      def names
        @sub['lots'].map { |l| l.valid? ? l.name : '' }
      end

      attr_reader :areas, :pieces

      # The lot that gives or takes the area.
      def neighbour(lot)
        lot < @areas.size - 1 ? lot + 1 : lot - 1
      end

      # Sets one lot to an exact area; its neighbour takes up the difference.
      def set_area(value, lot = @lot)
        raise ArgumentError, 'Those lots are no longer in the model' unless ready?
        other = neighbour(lot)
        both = @areas[lot] + @areas[other]
        unless value >= 0.01 && value <= both - 0.01
          raise ArgumentError, format('%s and %s have %.2f sq.m together, so the area must be less than that',
                                      names[lot], names[other], both)
        end
        list = @areas.dup
        list[lot] = value
        list[other] = both - value
        apply(list, [lot, other])
      end

      def apply(list, redraw)
        parcel = @sub['parcel']
        lots = @sub['lots']
        Builder.check_not_divided(@sub, redraw.map { |i| lots[i] })
        data = @sub['data'].merge('areas' => list[0...-1])
        pieces = Subdivide.split(parcel['points'], parcel['bulges'], @options.merge('areas' => data['areas']))
        Builder.operation('Move Division Line') do
          Builder.draw_lots(pieces, data, names, parcel, lots, @sub, redraw)
        end
        read(Builder.subdivision_of(@group))
        changed
      end

      # --- mouse ---------------------------------------------------------------

      def to_world(point)
        Builder.to_model(point[0], point[1], @sub['parcel']['elevation']).transform(@sub['transformation'])
      end

      # Survey position under the mouse, on the plane of the lots.
      def position(view, x, y)
        tr = @sub['transformation'].inverse
        eye, dir = view.pickray(x, y)
        a = eye.transform(tr)
        b = eye.offset(dir, 1000.0).transform(tr)
        z = Builder.height_of(@sub['parcel']['elevation'])
        return nil if (b.z - a.z).abs < 1e-6
        t = (z - a.z) / (b.z - a.z)
        Builder.to_survey(Geom::Point3d.new(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, z))[0, 2]
      end

      def nearest_line(view, x, y)
        found = (0...@pieces.size - 1).map do |i|
          a, b = @pieces[i]['cut'].map { |p| view.screen_coords(to_world(p)) }
          [TopoEdit.to_segment(x, y, [a.x.to_f, a.y.to_f], [b.x.to_f, b.y.to_f]), i]
        end
        distance, line = found.min_by(&:first)
        distance && distance < PICK_PIXELS ? line : nil
      end

      def onMouseMove(flags, x, y, view)
        return view.model.select_tool(nil) unless ready?
        @drag = @preview = nil if @drag && flags & MK_LBUTTON == 0
        if @drag
          drag_to(view, x, y)
        else
          @hover = nearest_line(view, x, y)
        end
        view.invalidate
      end

      # The line follows the mouse but stays between the lines beside it.
      def drag_to(view, x, y)
        point = position(view, x, y)
        return unless point
        parcel = @sub['parcel']
        found = Subdivide.line_at(parcel['points'], parcel['bulges'], @options, point)
        return unless found
        before = found['area'] - @areas[0...@drag].inject(0.0, :+)
        after = @areas[@drag] + @areas[@drag + 1] - before
        return if before < 0.01 || after < 0.01
        @preview = { 'cut' => found['cut'], 'before' => before, 'after' => after }
        Sketchup.vcb_value = format('%.2f', before)
      end

      def onLButtonDown(_flags, x, y, view)
        return unless ready?
        line = nearest_line(view, x, y)
        if line
          @drag = @lot = line
        else
          point = position(view, x, y)
          inside = point && @outlines.index { |o| Tin.inside?(point, o) }
          @lot = inside if inside
        end
        changed
      end

      def onLButtonUp(_flags, _x, _y, view)
        line = @drag
        preview = @preview
        @drag = @preview = nil
        attempt(view) { set_area(preview['before'], line) } if line && preview
      end

      def onUserText(text, view)
        attempt(view) do
          value = SurveyMath.number(text.to_s.strip.sub(/\s*(sq\.?\s*m|m2)\z/i, ''))
          raise ArgumentError, "Not a number: #{text}" unless value
          set_area(value)
        end
      end

      def attempt(view)
        yield
      rescue ArgumentError => e
        UI.messagebox(e.message)
      ensure
        view.invalidate
      end

      def onCancel(reason, view)
        if @drag || reason == 2 # Undo keeps the tool
          @drag = @preview = nil
          view.invalidate
        else
          view.model.select_tool(nil)
        end
      end

      def getExtents
        box = Geom::BoundingBox.new
        @sub['lots'].each { |l| box.add(l.bounds) if l.valid? }
        box
      end

      # --- drawing -------------------------------------------------------------

      def draw(view)
        return unless ready?
        view.line_width = 3
        view.drawing_color = 'blue'
        ring = @outlines[@lot].map { |p| to_world(p) }
        view.draw(GL_LINE_STRIP, ring + [ring.first])
        @pieces[0...-1].each_with_index do |piece, i|
          active = [@hover, @drag].include?(i)
          view.line_width = active ? 5 : 3
          view.drawing_color = active ? 'orange' : 'black'
          view.draw(GL_LINES, piece['cut'].map { |p| to_world(p) })
        end
        draw_preview(view) if @preview
      end

      def draw_preview(view)
        view.line_width = 3
        view.drawing_color = 'red'
        ends = @preview['cut'].map { |p| to_world(p) }
        view.draw(GL_LINES, ends)
        text = format('  %s: %.2f sq.m   %s: %.2f sq.m', names[@drag], @preview['before'],
                      names[@drag + 1], @preview['after'])
        view.draw_text(view.screen_coords(ends.last), text, Tools.text_style('red', 12, true))
      end
    end

    # Takes the direction of the division lines from the model: from a line
    # that is clicked ('line') or from two clicked points ('points').
    class PickDirection
      # frame: transformation of the lots being edited, if they were moved.
      def initialize(mode, frame = nil)
        @mode = mode == 'points' ? 'points' : 'line'
        @frame = frame ? frame.inverse : Geom::Transformation.new
        @ip = Sketchup::InputPoint.new
        @first = nil # input point of the first click
        @line = nil  # ends of the line under the mouse
      end

      def activate
        Dialog.tool_changed('pick_direction', @mode)
        update_status
      end

      def resume(view)
        update_status
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def update_status
        Sketchup.status_text =
          if @mode == 'line'
            'Click a line to follow its direction. Esc to cancel.'
          elsif @first
            'Click the second point. Esc to start again.'
          else
            'Click the first point. Esc to cancel.'
          end
      end

      # Ends of the line under the mouse, also inside groups, or nil.
      def line_under(view, x, y)
        helper = view.pick_helper
        helper.do_pick(x, y, PICK_PIXELS)
        (0...helper.count).each do |i|
          path = helper.path_at(i)
          next if Tools.text?(path)
          ends = ends_of(path.last)
          next unless ends
          tr = helper.transformation_at(i)
          ends = ends.map { |p| p.transform(tr) }
          return ends if flat_length(*ends) > 1e-3 # not a vertical line
        end
        nil
      end

      def ends_of(entity)
        case entity
        when Sketchup::Edge
          [entity.start.position, entity.end.position]
        when Sketchup::ConstructionLine
          [entity.position, entity.position.offset(entity.direction, Builder::M)]
        end
      end

      def flat_length(a, b)
        Math.hypot(b.x - a.x, b.y - a.y)
      end

      def onMouseMove(_flags, x, y, view)
        if @mode == 'line'
          @line = line_under(view, x, y)
        else
          @first ? @ip.pick(view, x, y, @first) : @ip.pick(view, x, y)
          view.tooltip = @ip.tooltip
        end
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        onMouseMove(0, x, y, view)
        if @mode == 'line'
          @line ? finish(@line, view) : UI.beep
        elsif @first.nil?
          @first = Sketchup::InputPoint.new
          @first.copy!(@ip)
          update_status
        elsif flat_length(@first.position, @ip.position) > 1e-3
          finish([@first.position, @ip.position], view)
        else
          UI.beep
        end
      end

      def finish(ends, view)
        a, b = ends.map { |p| p.transform(@frame) }.map { |p| [p.x.to_f, p.y.to_f] }
        # Hundredths of a second: exact to a millimetre over kilometres.
        Dialog.direction_picked(SurveyMath.format_bearing(SurveyMath.azimuth(a, b), 2), @mode == 'points' ? a : nil)
        view.model.select_tool(nil)
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo
        if @first
          @first = nil
          update_status
          view.invalidate
        else
          view.model.select_tool(nil)
        end
      end

      def getExtents
        box = Geom::BoundingBox.new
        box.add(@line) if @line
        box.add(@first.position) if @first
        box.add(@ip.position) if @mode == 'points' && @ip.valid?
        box
      end

      def draw(view)
        view.line_width = 5
        view.drawing_color = 'orange'
        view.draw(GL_LINES, @line) if @line
        return unless @mode == 'points' && @ip.valid?
        view.draw(GL_LINES, [@first.position, @ip.position]) if @first
        @first.draw(view) if @first
        @ip.draw(view)
      end
    end

    # Shared by the tools below: follows the mouse with SketchUp's snapping.
    class PointTool
      def initialize
        @ip = Sketchup::InputPoint.new
      end

      def activate
        Dialog.tool_changed(tool_name)
        update_status
      end

      def resume(view)
        update_status
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def update_status
        Sketchup.status_text = hint
      end

      def onMouseMove(_flags, x, y, view)
        @ip.pick(view, x, y)
        view.tooltip = @ip.tooltip
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        @ip.pick(view, x, y)
        clicked(@ip.position, view) if @ip.valid?
        view.invalidate
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2 # Undo
      end

      def getExtents
        box = Geom::BoundingBox.new
        box.add(@ip.position) if @ip.valid?
        box
      end

      def draw(view)
        @ip.draw(view) if @ip.valid?
      end

      # Coordinates beside a point, always with the elevation.
      def draw_reading(view, point, color)
        view.draw_points([point], 10, 3, color)
        s = view.screen_coords(point)
        view.draw_text(Geom::Point3d.new(s.x + 14, s.y + 10, 0), reading(point), Tools.text_style(color, 11, true))
      end

      def reading(point)
        props = Labels.types[Labels.current].merge('coordinates' => true, 'elevation' => true, 'stacked' => true)
        Labels.text(Builder.to_survey(point), props)
      end
    end

    # Picks the point that gets known coordinates. The dialog asks for them.
    class PickPoint < PointTool
      def tool_name
        'pick_reference'
      end

      def hint
        'Click the point whose coordinates you know, then type them in the dialog. Esc to cancel.'
      end

      def clicked(position, _view)
        @picked = position
        e, n, z = Builder.to_survey(position)
        Dialog.reference_picked({ 'point' => [position.x.to_f, position.y.to_f, position.z.to_f],
                                  'e' => format('%.3f', e), 'n' => format('%.3f', n), 'z' => format('%.3f', z) })
      end

      def draw(view)
        super
        draw_reading(view, @picked, 'red') if @picked
      end
    end

    # Shows the coordinates under the mouse; a click keeps a reading on screen.
    class InspectPoints < PointTool
      KEEP = 20

      attr_reader :kept

      def initialize
        super
        @kept = []
      end

      def tool_name
        'inspect'
      end

      def hint
        'Move over a point to read its coordinates. Click to keep a reading. Esc to finish.'
      end

      def clicked(position, _view)
        @kept << position
        @kept.shift if @kept.size > KEEP
        Dialog.point_inspected(reading(position))
        Sketchup.status_text = reading(position).tr("\n", ' ')
      end

      def draw(view)
        super
        @kept.each { |p| draw_reading(view, p, 'blue') }
        draw_reading(view, @ip.position, 'black') if @ip.valid?
      end

      def getExtents
        box = super
        @kept.each { |p| box.add(p) }
        box
      end
    end

    # Places coordinate labels: click the point, then where the text goes.
    class PlaceLabel < PointTool
      def initialize
        super
        @point = nil
        @text_at = nil
      end

      def tool_name
        'place_labels'
      end

      def hint
        @point ? 'Click where the text goes. Esc: pick another point.' : 'Click a point to label. Esc to finish.'
      end

      def onMouseMove(flags, x, y, view)
        return super unless @point
        @text_at = beside(view, x, y) || @text_at
        view.invalidate
      end

      def onLButtonDown(flags, x, y, view)
        return super unless @point
        text_at = beside(view, x, y)
        return UI.beep unless text_at
        Builder.operation('Coordinate Label') { Labels.add(@point, text_at) }
        restart(view)
      end

      def clicked(position, _view)
        @point = position
        @text_at = nil
        update_status
      end

      # Mouse position on the level plane through the point.
      def beside(view, x, y)
        eye, dir = view.pickray(x, y)
        return nil if dir.z.abs < 1e-3
        t = (@point.z - eye.z) / dir.z
        return nil if t < 0 && view.camera.perspective? # above the horizon
        Geom::Point3d.new(eye.x + dir.x * t, eye.y + dir.y * t, @point.z)
      end

      def restart(view)
        @point = @text_at = nil
        update_status
        view.invalidate
      end

      def onCancel(reason, view)
        return super if reason == 2 || @point.nil?
        restart(view)
      end

      def getExtents
        box = super
        [@point, @text_at].compact.each { |p| box.add(p) }
        box
      end

      def draw(view)
        return super unless @point
        draw_reading(view, @text_at || @point, 'blue')
        return unless @text_at
        view.line_width = 2
        view.drawing_color = 'blue'
        view.draw(GL_LINES, [@point, @text_at])
      end
    end

    # Shows lots over the model before they are created.
    class PreviewLots
      class << self
        attr_accessor :active
      end

      attr_reader :lots

      def initialize(lots, names, elevation, frame = nil)
        @elevation = elevation
        @frame = frame || Geom::Transformation.new
        update(lots, names)
      end

      def update(lots, names)
        @lots = lots
        @cuts = lots.map { |l| l['cut'] }.compact.map { |ends| ends.map { |p| to_world(p) } }
        @notes = lots.zip(names).map do |lot, name|
          outline = SurveyMath.outline(lot['points'], lot['bulges'], true)
          [to_world(Builder.centroid(outline)), "#{name}\n#{format('%.2f', lot['area'])} sq.m"]
        end
        Sketchup.active_model.active_view.invalidate
      end

      def to_world(point)
        Builder.to_model(point[0], point[1], @elevation).transform(@frame)
      end

      def activate
        PreviewLots.active = self
        Dialog.tool_changed('preview')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Sketchup.status_text = 'Preview only: nothing is created yet. Click or press Esc to close it.'
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        PreviewLots.active = nil if PreviewLots.active == self
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def onLButtonDown(_flags, _x, _y, view)
        view.model.select_tool(nil)
      end

      def onCancel(_reason, view)
        view.model.select_tool(nil)
      end

      def getExtents
        box = Geom::BoundingBox.new
        @cuts.each { |ends| box.add(ends) }
        @notes.each { |at, _| box.add(at) }
        box
      end

      def draw(view)
        view.line_width = 4
        view.drawing_color = 'orange'
        @cuts.each { |ends| view.draw(GL_LINES, ends) }
        @notes.each { |at, text| view.draw_text(view.screen_coords(at), text, Tools.text_style('red', 12, true)) }
      end
    end

    # Click the corner of a property line that becomes corner 1.
    class PickCorner
      def initialize(line, &done)
        @line = line
        @done = done
        @hover = nil
      end

      def activate
        Dialog.tool_changed('pick_corner')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Sketchup.status_text = 'Click the corner that becomes corner 1. Esc to cancel.'
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def corners
        JSON.parse(@line.get_attribute(Builder::DICT, 'boundary'))['points'].map { |p| Geom::Point3d.new(*p).transform(@line.transformation) }
      end

      def near(view, x, y)
        i, far = corners.each_with_index.map { |p, k| s = view.screen_coords(p); [k, Math.hypot(s.x - x, s.y - y)] }.min_by(&:last)
        far < PICK_PIXELS * 2 ? i : nil
      end

      def onMouseMove(_flags, x, y, view)
        return view.model.select_tool(nil) unless @line.valid?
        @hover = near(view, x, y)
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        return view.model.select_tool(nil) unless @line.valid?
        i = near(view, x, y)
        return UI.beep unless i
        view.model.select_tool(nil)
        @done.call(i)
        Dialog.context_changed
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2
      end

      def getExtents
        Geom::BoundingBox.new.add(@line.valid? ? corners : [])
      end

      def draw(view)
        return unless @line.valid?
        points = corners
        view.draw_points(points, 10, 2, 'blue')
        return unless @hover
        view.draw_points([points[@hover]], 14, 2, 'orange')
        view.draw_text(view.screen_coords(points[@hover]), '   1', Tools.text_style('red', 14, true))
      end
    end

    # Click something to take over its colour.
    class MatchColor
      def activate
        Dialog.tool_changed('match_color')
        resume(Sketchup.active_model.active_view)
      end

      def resume(_view)
        Sketchup.status_text = 'Click something in the model to take its colour. Esc to cancel.'
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      # The material that shows: that of the face or edge, or of a group around it.
      def color_under(view, x, y)
        helper = view.pick_helper
        helper.do_pick(x, y)
        (0...helper.count).each do |i|
          path = helper.path_at(i)
          paint = path.reverse.map { |e| e.respond_to?(:material) ? e.material : nil }.compact.first
          paint ||= path.last.back_material if path.last.is_a?(Sketchup::Face)
          return Looks.hex(paint.color) if paint
        end
        nil
      end

      def onLButtonDown(_flags, x, y, view)
        found = color_under(view, x, y)
        return Dialog.tell('That has no colour of its own. Click something that is painted.') unless found
        view.model.select_tool(nil)
        Dialog.color_matched(found)
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2
      end
    end

    # Click the side of a parcel that faces the road.
    class PickSide
      def initialize(parcel, frame = nil)
        frame ||= Geom::Transformation.new
        points = parcel['points']
        @sides = points.each_index.map do |i|
          curve = SurveyMath.segment_points(points[i], points[(i + 1) % points.size], parcel['bulges'][i] || 0.0)
          curve.map { |p| Builder.to_model(p[0], p[1], parcel['elevation']).transform(frame) }
        end
        @hover = nil
      end

      def activate
        Dialog.tool_changed('pick_side')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Sketchup.status_text = 'Click the side that faces the road. It must be straight. Esc to cancel.'
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def side_under(view, x, y)
        near = @sides.each_with_index.map do |side, i|
          ends = side.map { |p| view.screen_coords(p) }.map { |s| [s.x.to_f, s.y.to_f] }
          [ends.each_cons(2).map { |a, b| TopoEdit.to_segment(x, y, a, b) }.min, i]
        end
        distance, side = near.min_by(&:first)
        distance && distance < PICK_PIXELS ? side : nil
      end

      def onMouseMove(_flags, x, y, view)
        @hover = side_under(view, x, y)
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        side = side_under(view, x, y)
        return UI.beep if side.nil? || @sides[side].size > 2
        Dialog.side_picked(side + 1)
        view.model.select_tool(nil)
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2 # Undo
      end

      def getExtents
        box = Geom::BoundingBox.new
        @sides.each { |side| box.add(side) }
        box
      end

      def draw(view)
        return unless @hover
        view.line_width = 6
        view.drawing_color = @sides[@hover].size > 2 ? 'gray' : 'orange'
        view.draw(GL_LINE_STRIP, @sides[@hover])
      end
    end
  end
end
