# encoding: UTF-8
# frozen_string_literal: true

# Interactive viewport tools. Heights shown and typed are in metres.
module SiteSurveyTools
  module Tools
    # SketchUp still uses a tool after its own click or key press was answered. When the
    # tool has made place for another one by then, SketchUp can crash. So a tool that is
    # chosen while one of ours answers waits until SketchUp is done with it.
    EVENTS = %i[onLButtonDown onLButtonUp onLButtonDoubleClick onMouseMove onKeyDown onKeyUp onReturn onUserText
                onCancel activate deactivate].freeze
    @depth = 0

    class << self
      # Starts a tool, or with nil goes back to Select. Always through here.
      def choose(tool)
        @wanted = [Sketchup.active_model, tool]
        settle if @depth.zero?
      end

      def answering
        @depth += 1
        yield
      ensure
        @depth -= 1
        later { settle } if @wanted && @depth.zero?
      end

      # A window that asks something lets timers through while SketchUp still waits for
      # the tool: then it is tried again.
      def settle
        return unless @wanted
        return later { settle } if @depth > 0
        model, tool = @wanted
        @wanted = nil
        model.select_tool(tool) if model && model == Sketchup.active_model
        told = @told
        @told = nil
        told.each(&:call) if told
      end

      # What is to be said about a click that also ends its tool: after the tool is gone,
      # or the panel would wipe it out with the text of the tool.
      def afterwards(&block)
        return yield unless @wanted && @depth > 0
        (@told ||= []) << block
      end

      def later(&block)
        UI.start_timer(0, false, &block)
      end

      # With as many parameters as the tool has: SketchUp may look at that.
      def answer_for(event, count)
        names = count < 0 ? '*all' : (1..count).map { |i| "a#{i}" }.join(', ')
        "def #{event}(#{names}); Tools.answering { super(#{names}) }; end"
      end

      # Every tool of this module gets the care above, for the events that it has.
      def guard_all
        constants.map { |name| const_get(name) }.grep(Class).each do |tool|
          mine = EVENTS.select { |event| tool.method_defined?(event) }
          next if mine.empty? || tool.const_defined?(:Guarded, false)
          care = Module.new
          mine.each { |event| care.module_eval(answer_for(event, tool.instance_method(event).arity)) }
          tool.const_set(:Guarded, care)
          tool.send(:prepend, care)
        end
      end
    end

    # For the class of a tool: the one in use, so that the window can talk to it.
    module Running
      # One that was left in another model does not count.
      def active
        @active if @active_in == Sketchup.active_model
      end

      def active=(tool)
        @active = tool
        @active_in = tool && Sketchup.active_model
      end
    end

    # For tools that change what is selected. On Windows SketchUp does not pass on the
    # Delete key: it erases the selection, so all of the line or the lots, and the tool
    # only hears that the key comes up. So nothing is selected while the tool runs, and
    # the plugin itself remembers what it is about.
    module Held
      DELETE = 46

      def activate
        Builder.hold
        super
      end

      def deactivate(view)
        super
        Builder.let_go
      end

      def onKeyDown(key, repeat, flags, view)
        @delete_came = true if key == DELETE
        defined?(super) ? super : false
      end

      # Does what the key would have done, unless it did come through.
      def onKeyUp(key, repeat, flags, view)
        came = @delete_came
        @delete_came = false if key == DELETE
        return onKeyDown(key, repeat, flags, view).tap { @delete_came = false } if key == DELETE && !came
        defined?(super) ? super : false
      end
    end

    PICK_PIXELS = 12

    # Text size options. SketchUp 2025 replaced the platform-dependent :size.
    def self.text_style(color, points, bold)
      @size_key ||= Sketchup.version.to_i >= 25 ? :point_size : :size
      { color: color, bold: bold, @size_key => points }
    end

    # Whether a pick path leads into the text of a property line or lot, or into a
    # coordinate label. Letters have edges and faces too, but nobody means those.
    def self.text?(path)
      owner = path.rindex { |e| e.is_a?(Sketchup::Group) && e.get_attribute(Builder::DICT, 'kind') == 'property_line' }
      return true if owner && [Sketchup::Group, Sketchup::Text].any? { |c| path[owner + 1].is_a?(c) }
      tag = Looks::DEFAULTS['text_tag'] # text that was taken out of its line
      path.any? { |e| Labels.label?(e) || (e.respond_to?(:layer) && e.layer && e.layer.name == tag) }
    end

    # A place on the screen as a point of the model, on the plane through a point that
    # faces the viewer. nil if the point is behind the viewer.
    def self.facing(view, point, x, y)
      eye, dir = view.pickray(x, y)
      look = view.camera.direction
      look = [look.x.to_f, look.y.to_f, look.z.to_f]
      ray = [dir.x.to_f, dir.y.to_f, dir.z.to_f]
      slant = Attach.dot(ray, look)
      return nil if slant.abs < 1e-6
      t = Attach.dot(Attach.arrow(eye, point), look) / slant
      return nil if t <= 0 && view.camera.perspective?
      Attach.along(eye, [ray], [t])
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
        Guide.say "Click to place points (#{@points.size}). Type a height in metres for " \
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
        Tools.choose(nil)
      rescue ArgumentError => e
        UI.messagebox(e.message)
      end

      def onCancel(_reason, view)
        if @points.empty?
          Tools.choose(nil)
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
        Guide.draw(view)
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
      prepend Held
      MODES = { 'move' => 'Select and move points', 'add' => 'Add points', 'delete' => 'Delete points' }.freeze
      LABEL_ALL = 150      # with more points than this, only label those near the cursor
      LABEL_PIXELS = 110

      # How high new points go. 'by': 'ground' (value is an offset from the ground) or
      # 'level' (value is measured from the base). 'base': 'set' (the coordinates that
      # were set), 'zero' (height 0 of SketchUp) or 'own' (the elevation 'own').
      PLACING = { 'by' => 'ground', 'offset' => 0.0, 'level' => nil, 'base' => 'set', 'own' => nil }.freeze

      class << self
        include Running

        # Kept while working on the same ground. Another one starts afresh, so that an
        # elevation is not carried over by accident.
        def placing_for(group)
          return @placing if @placing && @placing_of == group.persistent_id
          @placing_of = group.persistent_id
          @placing = PLACING
        end

        attr_writer :placing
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
        Dialog.placing_changed(placing.merge('text' => placing_text)) if @mode == 'add' && @group.valid?
      end

      def enableVCB?
        true
      end

      def update_status
        hint = {
          'move' => 'Click a point (Ctrl+click for more), then type its height (12.500, +0.050, -0.050), ' \
                    'drag it, or press the Up/Down arrows.',
          'add' => "Click on the ground to add a point. #{placing_text} Then type another height if it needs one.",
          'delete' => 'Click an inside point to delete it.'
        }[@mode]
        soft = @radius > 0 ? " Soft radius #{@radius} m." : ''
        Guide.say "#{hint}#{soft} Right-click for options."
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
        put(x, y, new_height(ground_height(x, y)))
      end

      # x, y and z in the ground's own metres; z nil is on the ground.
      def put(x, y, z)
        ground = ground_height(x, y)
        return if z && ground && !sensible?(z, ground)
        new_data, index = TopoEdit.add(data, x, y, z)
        commit(new_data, 'Add Topo Point')
        @selected = [index]
        changed
      end

      # Asks about heights that are probably a slip, such as a missing point.
      def sensible?(z, ground)
        low, high = data['points'].map { |p| p[2] }.minmax
        off = z - ground
        return true if off.abs <= [10.0, (high - low) * 2.0].max
        text = format('This point would be %.2f m %s the ground (elevation %.3f). Add it anyway?', off.abs,
                      off > 0 ? 'above' : 'below', survey_height(z))
        UI.messagebox(text, MB_OKCANCEL) == IDOK
      end

      # --- how high new points go

      def placing
        EditPoints.placing_for(@group)
      end

      def place_by(settings)
        EditPoints.placing_for(@group)
        EditPoints.placing = PLACING.merge(settings)
        changed
      end

      # Height of the ground at a place in its own metres, or nil outside it.
      def ground_height(x, y)
        now = data
        if @looked != @text
          @looked = @text
          @grid = Earth::Grid.new(now['points'], now['triangles'])
        end
        i = @grid.near([x - 1e-6, y - 1e-6, x + 1e-6, y + 1e-6]).find do |k|
          Detail.holds?(now['triangles'][k].map { |v| now['points'][v] }, [x, y], 1e-6)
        end
        i && Earth.height(Earth.plane(*now['triangles'][i].map { |v| now['points'][v] }), [x, y])
      end

      # The elevation new points get when they are not measured from the ground.
      def level
        value = placing['level']
        raise ArgumentError, 'First type the elevation for new points in the window' unless value
        case placing['base']
        when 'zero' then value + Builder.origin_z
        when 'own'
          raise ArgumentError, 'First type the elevation that heights are measured from' unless placing['own']
          value + placing['own']
        else value
        end
      end

      # In the ground's own metres, or nil for on the ground.
      def new_height(ground)
        if placing['by'] == 'ground'
          return nil if placing['offset'].zero? || ground.nil?
          return ground + placing['offset']
        end
        to_own(level)
      end

      # From an elevation to the ground's own height, and back. The ground stands level.
      def to_own(elevation)
        local_metres(Geom::Point3d.new(*world_points[0].to_a[0, 2], Builder.height_of(elevation)))[2]
      end

      def survey_height(own)
        p = data['points'][0]
        Builder.elevation_of(Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, own * Builder::M).transform(@group.transformation).z)
      end

      def placing_text
        if placing['by'] == 'ground'
          return 'It goes on the ground.' if placing['offset'].zero?
          return format('It goes %.3f m %s the ground.', placing['offset'].abs, placing['offset'] > 0 ? 'above' : 'below')
        end
        format('It gets elevation %.3f.', level)
      rescue ArgumentError => e
        "#{e.message}."
      end

      # Adds a point at survey coordinates; on the surface if elevation is nil.
      def add_at_coordinates(east, north, elevation = nil)
        target = Builder.to_model(east, north, elevation || Builder.origin_z)
        x, y, z = local_metres(target)
        put(x, y, elevation ? z : new_height(ground_height(x, y)))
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
        Dialog.tell(e.message)
      ensure
        view.invalidate
      end

      # Where a new point goes: on a point or edge that the mouse snaps to, and else on
      # the ground itself, also when something stands in front of it.
      def aim(view, x, y)
        @ip.pick(view, x, y)
        return @ip.position if @ip.valid? && @ip.degrees_of_freedom < 2
        helper = view.pick_helper
        helper.do_pick(x, y)
        found = (0...helper.count).find do |i|
          path = helper.path_at(i)
          path.include?(@group) && path.last.is_a?(Sketchup::Face) && path.last.normal.z > 0.001
        end
        return @ip.position unless found
        tr = helper.transformation_at(found)
        face = helper.path_at(found).last
        corners = face.outer_loop.vertices.first(3).map { |v| v.position.transform(tr) }
        Geom.intersect_line_plane(view.pickray(x, y), Geom.fit_plane_to_points(corners)) || @ip.position
      end

      # --- events --------------------------------------------------------------

      def onMouseMove(flags, x, y, view)
        return Tools.choose(nil) unless @group.valid?
        @cursor = [x, y]
        # The button may have been released outside the window.
        @drag = @preview = nil if @drag && flags & MK_LBUTTON == 0
        if @drag
          @drag[:moving] ||= Math.hypot(x - @drag[:x], y - @drag[:y]) > 5
          drag_to(view, x, y) if @drag[:moving]
        else
          @hover = nearest(view, x, y)
          @aim = @mode == 'add' && @hover.nil? ? aim(view, x, y) : nil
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
            there = nearest(view, x, y)
            if there
              select(there)
              Guide.say 'There is already a point here. It is selected: type its height.'
            else
              add_at(aim(view, x, y))
              @aim = nil
            end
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
          Tools.choose(nil)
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
        menu.add_item('Finish') { Tools.later { Tools.choose(nil) } }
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
        Guide.draw(view)
        return unless @group.valid?
        points = world_points
        view.draw_points(points, 7, 2, 'black')
        view.draw_points([points[@hover]], 11, 2, 'orange') if @hover && points[@hover]
        chosen = @selected.map { |i| points[i] }.compact
        view.draw_points(chosen, 11, 2, 'blue') unless chosen.empty?
        draw_labels(view, points)
        draw_aim(view) if @mode == 'add' && @aim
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

      # The place, the ground there and the height the point will get.
      def draw_aim(view)
        @ip.draw(view) if @ip.valid? && @ip.degrees_of_freedom < 2
        x, y, = local_metres(@aim)
        ground = ground_height(x, y)
        return unless ground
        own = begin
          new_height(ground)
        rescue ArgumentError
          nil
        end
        at = ->(z) { Geom::Point3d.new(x * Builder::M, y * Builder::M, z * Builder::M).transform(@group.transformation) }
        text = format('   ground %.3f', survey_height(ground))
        if own
          view.line_width = 2
          view.drawing_color = 'red'
          view.draw(GL_LINES, [at.call(ground), at.call(own)]) if (own - ground).abs > 1e-3
          text = format('   %.3f  (ground %.3f, %+.3f)', survey_height(own), survey_height(ground), own - ground)
        end
        view.draw_points([at.call(own || ground)], 11, 2, 'red')
        view.draw_text(view.screen_coords(at.call(own || ground)), text, Tools.text_style('red', 12, true))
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

    # Takes the direction of the division lines from the model: from a line
    # that is clicked ('line') or from two clicked points ('points').
    class PickDirection
      include LockingPoints

      # frame: transformation of the lots being edited, if they were moved.
      # Gives the direction to the block in degrees, or else to the dialog.
      def initialize(mode, frame = nil, &done)
        @done = done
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
            "Click the second point. Esc to start again. #{KEYS_HINT}"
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

      def lock_start
        @first && lock_plan(@first.position)
      end

      def onKeyDown(key, repeat, _flags, view)
        @mode == 'points' && lock_key(key, repeat, view)
      end

      def onKeyUp(key, _repeat, _flags, view)
        lock_key_up(key, view)
      end

      def onMouseMove(flags, x, y, view)
        if @mode == 'line'
          @line = line_under(view, x, y)
        else
          lock_seen(flags, x, y)
          @first ? @ip.pick(view, x, y, @first) : @ip.pick(view, x, y)
          @at = steer_point(view, @ip)
          view.tooltip = @ip.tooltip
        end
        view.invalidate
      end

      def onLButtonDown(flags, x, y, view)
        onMouseMove(flags, x, y, view)
        if @mode == 'line'
          @line ? finish(@line, view) : UI.beep
        elsif @first.nil?
          @first = Sketchup::InputPoint.new
          @first.copy!(@ip)
          update_status
        elsif flat_length(@first.position, @at) > 1e-3
          finish([@first.position, @at], view)
        else
          UI.beep
        end
      end

      def finish(ends, _view)
        a, b = ends.map { |p| p.transform(@frame) }.map { |p| [p.x.to_f, p.y.to_f] }
        # Hundredths of a second: exact to a millimetre over kilometres.
        Tools.choose(nil)
        return @done.call(SurveyMath.azimuth(a, b)) if @done
        Dialog.direction_picked(SurveyMath.format_bearing(SurveyMath.azimuth(a, b), 2))
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo
        lock_done
        if @first
          @first = nil
          update_status
          view.invalidate
        else
          Tools.choose(nil)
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
        Guide.draw(view)
        view.line_width = 5
        view.drawing_color = 'orange'
        view.draw(GL_LINES, @line) if @line
        return unless @mode == 'points' && @ip.valid?
        if @first && @at
          draw_lock(view)
          view.line_width = lock_width(5)
          view.drawing_color = lock_color('orange')
          view.draw(GL_LINES, [@first.position, @at])
        end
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
        Guide.say hint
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

      def onCancel(reason, _view)
        Tools.choose(nil) unless reason == 2 # Undo
      end

      def getExtents
        box = Geom::BoundingBox.new
        box.add(@ip.position) if @ip.valid?
        box
      end

      def draw(view)
        Guide.draw(view)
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
        Guide.draw(view)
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
        Guide.draw(view)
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
      include LockingPoints

      NOTHING = 'There is nothing at this point. A label must be on something, so that it can follow it: ' \
                'click a corner, a line, a face or a guide point. To mark an empty spot, put a guide point there first.'

      def initialize
        super
        @point = nil
        @text_at = nil
      end

      def tool_name
        'place_labels'
      end

      def hint
        @point ? 'Click where the text goes. Arrow keys or Shift lock the direction. Esc: pick another point.' : 'Click a corner, line, face or guide point to label. Esc to finish.'
      end

      def lock_start
        @point && lock_plan(@point)
      end

      def onKeyDown(key, repeat, _flags, view)
        lock_key(key, repeat, view)
      end

      def onKeyUp(key, _repeat, _flags, view)
        lock_key_up(key, view)
      end

      def onMouseMove(flags, x, y, view)
        lock_seen(flags, x, y)
        unless @point
          super
          view.tooltip = 'Nothing here to attach a label to' unless Attach.anything?(@ip)
          return
        end
        @text_at = beside(view, x, y) || @text_at
        view.invalidate
      end

      def onLButtonDown(flags, x, y, view)
        return super unless @point
        text_at = beside(view, x, y)
        return UI.beep unless text_at
        Builder.operation('Coordinate Label') { Labels.add(@point, text_at, Labels.current, @link) }
        restart(view)
      end

      def clicked(position, _view)
        return Dialog.tell('Close the open group first. Labels stay outside groups.') if Sketchup.active_model.active_path
        @link = Attach.from_pick(@ip)
        return Dialog.tell(NOTHING) unless @link
        @point = position
        @text_at = nil
        update_status
      end

      # Where the text goes: at the mouse, and as far from the viewer as the point, as
      # with a text of SketchUp. On a level plane it would run far off in a 3D view.
      def beside(view, x, y)
        here = Tools.facing(view, @point, x, y)
        return nil unless here
        @lock_z = @point.z.to_f
        steer(view, lock_plan(here), false) # Shift holds the direction that this has
        return along_lock(view, x, y) || here if lock.way
        flat = Labels.types[Labels.current]['style'] == 'flat'
        flat ? on_level(view, x, y, here) : here
      end

      # The place on the locked line that is closest to the mouse.
      def along_lock(view, x, y)
        eye, dir = view.pickray(x, y)
        way = [lock.way[0], lock.way[1], 0.0]
        ray = [dir.x.to_f, dir.y.to_f, dir.z.to_f]
        off = Attach.arrow(eye, @point)
        a = Attach.dot(way, way)
        b = Attach.dot(way, ray)
        c = Attach.dot(ray, ray)
        whole = a * c - b * b
        return nil if whole < 1e-4 * a * c # looking along the line
        Attach.along(@point, [way], [(b * Attach.dot(ray, off) - c * Attach.dot(way, off)) / whole])
      end

      # Letters on the ground stay level with the point, but not much further away
      # than they look.
      def on_level(view, x, y, here)
        near = Geom::Point3d.new(here.x, here.y, @point.z)
        eye, dir = view.pickray(x, y)
        return near if dir.z.abs < 1e-3
        t = (@point.z - eye.z).to_f / dir.z
        return near if t < 0 && view.camera.perspective?
        level = Geom::Point3d.new(eye.x + dir.x * t, eye.y + dir.y * t, @point.z)
        level.distance(@point).to_f > here.distance(@point).to_f * 3 ? near : level
      end

      def restart(view)
        @point = @text_at = nil
        lock_done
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
        Guide.draw(view)
        return super unless @point
        draw_reading(view, @text_at || @point, 'blue')
        return unless @text_at
        draw_lock(view)
        view.line_width = lock_width(2)
        view.drawing_color = lock_color('blue')
        view.draw(GL_LINES, [@point, @text_at])
      end
    end

    # Shows lots over the model before they are created.
    class PreviewLots
      class << self
        include Running
      end

      def initialize(plan, frame)
        to_world = ->(p) { Builder.plan_point(plan, p).transform(frame) }
        lots, slices = Slices.evaluate(plan)
        @cuts = slices.select { |s| Slices.line?(s) }.map { |s| [s['a'], s['b']].map(&to_world) }
        @notes = lots.map do |id, lot|
          outline = SurveyMath.outline(lot['points'], lot['bulges'], true)
          [to_world.call(Builder.centroid(outline)), "Lot #{id}\n#{Units.area(lot['area'])}"]
        end
      end

      def activate
        PreviewLots.active = self
        Dialog.tool_changed('preview')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Guide.say 'Preview only: nothing is created yet. Click or press Esc to close it.'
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

      def onLButtonDown(_flags, _x, _y, _view)
        Tools.choose(nil)
      end

      def onCancel(_reason, _view)
        Tools.choose(nil)
      end

      def getExtents
        box = Geom::BoundingBox.new
        @cuts.each { |ends| box.add(ends) }
        @notes.each { |at, _| box.add(at) }
        box
      end

      def draw(view)
        Guide.draw(view)
        draw_lots(view)
      end

      def draw_lots(view)
        view.line_width = 4
        view.drawing_color = 'orange'
        @cuts.each { |ends| view.draw(GL_LINES, ends) }
        @notes.each { |at, text| view.draw_text(view.screen_coords(at), text, Tools.text_style('red', 12, true)) }
      end
    end

    # Click the corner that becomes corner 1, on any of some property lines.
    class PickCorner
      def initialize(lines, &done)
        @lines = lines
        @done = done
        @hover = nil
      end

      def activate
        Dialog.tool_changed('pick_corner')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Guide.say 'Click the corner that becomes corner 1. Esc to cancel.'
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      # [[place, line, number from 0]]
      def spots
        @lines.select(&:valid?).flat_map do |line|
          JSON.parse(line.get_attribute(Builder::DICT, 'boundary'))['points'].each_with_index.map do |p, i|
            [Geom::Point3d.new(*p).transform(line.transformation), line, i]
          end
        end
      end

      def corners
        spots.map(&:first)
      end

      def near(view, x, y)
        i, far = corners.each_with_index.map { |p, k| s = view.screen_coords(p); [k, Math.hypot(s.x - x, s.y - y)] }.min_by(&:last)
        far < PICK_PIXELS * 2 ? i : nil
      end

      def onMouseMove(_flags, x, y, view)
        return Tools.choose(nil) unless @lines.any?(&:valid?)
        @hover = near(view, x, y)
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        return Tools.choose(nil) unless @lines.any?(&:valid?)
        i = near(view, x, y)
        return UI.beep unless i
        _, line, number = spots[i]
        Tools.choose(nil)
        @done.call(line, number)
        Dialog.context_changed
      end

      def onCancel(reason, _view)
        Tools.choose(nil) unless reason == 2
      end

      def getExtents
        box = Geom::BoundingBox.new
        corners.each { |p| box.add(p) }
        box
      end

      def draw(view)
        Guide.draw(view)
        points = corners
        return if points.empty?
        view.draw_points(points, 10, 2, 'blue')
        return unless @hover && points[@hover]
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
        Guide.say 'Click something in the model to take its colour. Esc to cancel.'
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
        Tools.choose(nil)
        Dialog.color_matched(found)
      end

      def onCancel(reason, _view)
        Tools.choose(nil) unless reason == 2
      end
    end
  end
end
