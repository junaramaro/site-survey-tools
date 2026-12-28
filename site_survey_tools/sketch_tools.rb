# encoding: UTF-8
# frozen_string_literal: true

# Viewport tools for drawing and shaping toposolids.
module SiteSurveyTools
  module Tools
    # Draws an outline or a line, shape by shape. purpose:
    #   'new'      the outline of a new toposolid
    #   'split'    a crease in the ground
    #   'contour'  a crease at one elevation
    # The dialog can change the shape at any time; finishing is up to it too.
    class SketchTool
      include Locking

      PICKS = %w[pick_edges pick_line pick_face].freeze

      class << self
        include Running
      end

      attr_reader :sketch, :purpose, :shape, :source, :group

      def initialize(purpose, shape, settings, group = nil)
        @purpose = purpose
        @group = group
        @sketch = Sketch.new('line', settings)
        @source = nil # a picked face or property line, for its heights
        @ip = Sketchup::InputPoint.new
        @mouse = nil
        change_shape(shape, settings)
      end

      def change_shape(shape, settings)
        @shape = shape
        @sketch.settings = settings
        @sketch.shape = shape unless PICKS.include?(shape)
        update_status
      end

      def activate
        SketchTool.active = self
        Dialog.tool_changed('sketch', @purpose)
        resume(Sketchup.active_model.active_view)
        tell
      end

      def resume(view)
        update_status
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        SketchTool.active = nil if SketchTool.active == self
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def enableVCB?
        true
      end

      HINTS = {
        'line' => 'Click corner after corner, or type a length, or a length and bearing like 12.5; N 45 E.',
        'rectangle' => 'Click two opposite corners, or type the size like 20,15 after the first.',
        'turned' => 'Click the two ends of one side, then click for the depth.',
        'polygon' => 'Click the centre, then click or type the radius.',
        'circle' => 'Click the centre, then click or type the radius.',
        'ellipse' => 'Click the centre, then the end of each axis.',
        'arc' => 'Click the start, the end and then a point on the arc, or type its radius.',
        'centre_arc' => 'Click the centre, the start and then the direction of the end.',
        'tangent' => 'Click the end of the arc. It continues smoothly from the last side.',
        'fillet' => 'Click near a corner to round it.',
        'curve' => 'Click points along the curve. Double-click or press Enter to end it.',
        'pick_edges' => 'Click an edge. Edges connected to it come along.',
        'pick_line' => 'Click a property line or lot.',
        'pick_face' => 'Click a face.'
      }.freeze

      def update_status
        Guide.say "#{HINTS[@shape]} Backspace: undo. Enter: finish. Esc: cancel. #{KEYS_HINT if lock_start}"
        Sketchup.vcb_label = { 'line' => 'Length (m)', 'rectangle' => 'Size (m)', 'turned' => 'Length (m)' }[@shape] || 'Radius (m)'
        Sketchup.vcb_value = ''
      end

      # What the dialog shows about the sketch.
      def tell
        Dialog.sketch_changed(@sketch.info.merge('crosses' => !@sketch.crossings.empty?))
      end

      # --- places ------------------------------------------------------------------

      # Sketch metres to model position. New ground is drawn in survey coordinates
      # around the origin; on existing ground, in its own.
      def world(p)
        return Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, @height || 0.0) unless @group
        z = @surface ? height_at(p) : 0.0
        Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, (z + 0.02) * Builder::M).transform(@group.transformation)
      end

      attr_writer :height # of the drawing plane of new ground, model inches

      # Ground heights are looked up often while drawing, so they are kept.
      def height_at(p)
        @heights ||= {}
        @heights = {} if @heights.size > 5000
        @heights[[p[0].round(2), p[1].round(2)]] ||= Tin.elevation_at(p[0], p[1], *@surface)
      end

      def ground
        return unless @group
        text = @group.get_attribute(Builder::DICT, 'topo')
        return if text == @text
        @text = text
        data = Builder.topo_data(@group)
        @surface = [data['points'], data['triangles']]
        @heights = {}
      end

      def flat(point)
        q = @group ? point.transform(@group.transformation.inverse) : point
        [Tools.metres(q.x), Tools.metres(q.y)]
      end
      alias lock_plan flat
      alias lock_world world

      # The last click of some shapes is a depth or a bulge, which has no direction.
      def lock_start
        return nil if %w[rectangle fillet].include?(@shape) || PICKS.include?(@shape) || @sketch.closed
        last = %w[turned arc ellipse centre_arc].include?(@shape) && @sketch.needed - @sketch.clicks.size == 1
        return @shape == 'centre_arc' ? @sketch.clicks.first : nil if last
        @sketch.clicks.last || @sketch.points.last
      end

      def lock_sides
        points = @sketch.points
        @sketch.bulges.each_index.select { |i| points[i + 1] && @sketch.bulges[i].abs < 1e-9 }.map { |i| points[i, 2] }
      end

      # A click near the first corner closes the outline.
      def closing(view)
        first = @sketch.points.first
        # Two corners are enough for a curve back to the first one. The bend of an arc
        # is not a corner.
        least = %w[arc tangent].include?(@shape) ? 2 : 3
        return nil if first.nil? || @sketch.closed || @sketch.points.size < least || (@shape == 'arc' && @sketch.clicks.size == 1)
        s = view.screen_coords(world(first))
        first.dup if yield(s.x.to_f, s.y.to_f) < PICK_PIXELS
      end

      def place(view, x, y)
        unless lock.way
          first = closing(view) { |u, v| Math.hypot(u - x, v - y) }
          return first if first
        end
        @ip.pick(view, x, y)
        snapped = @ip.valid? && @ip.degrees_of_freedom < 2
        p = @group || snapped ? flat(@ip.position) : on_level(view, x, y)
        return p unless p && lock_start
        p = steer(view, p, !snapped, lock_edge_of(@ip))
        (lock.way && closing(view) { lock_pixels(view, @sketch.points.first, p) }) || p
      end

      # Under the mouse on the drawing plane of new ground.
      def on_level(view, x, y)
        eye, dir = view.pickray(x, y)
        return nil if dir.z.to_f.abs < 1e-6
        t = ((@height || 0.0) - eye.z.to_f) / dir.z.to_f
        flat(Geom::Point3d.new(eye.x.to_f + dir.x.to_f * t, eye.y.to_f + dir.y.to_f * t, 0))
      end

      # --- events --------------------------------------------------------------------

      def attempt(view)
        return view.model.select_tool(nil) if @group && !@group.valid?
        ground
        yield
      rescue ArgumentError => e
        @sketch.clicks.pop unless PICKS.include?(@shape)
        Dialog.tell(e.message)
      ensure
        view.invalidate
      end

      def onMouseMove(flags, x, y, view)
        lock_seen(flags, x, y)
        ground
        if PICKS.include?(@shape)
          @hover = under(view, x, y)
        else
          @mouse = place(view, x, y)
          view.tooltip = @ip.tooltip
          show_length
        end
        view.invalidate
      end

      def show_length
        last = @sketch.clicks.last || @sketch.points.last
        Sketchup.vcb_value = format('%.3f', SurveyMath.distance(last, @mouse)) if last && @mouse && @shape != 'fillet'
      end

      def onLButtonDown(_flags, x, y, view)
        attempt(view) do
          if PICKS.include?(@shape)
            take(under(view, x, y))
          else
            p = place(view, x, y)
            add(p) if p
          end
        end
      end

      def onLButtonDoubleClick(_flags, _x, _y, view)
        attempt(view) do
          @sketch.clicks.pop if @sketch.clicks.size > 1 && SurveyMath.distance(*@sketch.clicks.last(2)) < 1e-6
          @sketch.finish_curve
          tell
        end
      end

      def add(p)
        first = @sketch.points.first
        if first && !@sketch.closed && @sketch.points.size > 2 && @sketch.clicks.empty? &&
           @shape == 'line' && SurveyMath.distance(first, p) < 1e-6
          @sketch.close
        else
          @sketch.click(p)
        end
        lock_done
        tell
        Dialog.sketch_done if @purpose == 'new' && @sketch.closed && !Dialog.open?
      end

      def onReturn(view)
        attempt(view) do
          next tell if @sketch.finish_curve
          Dialog.sketch_done
        end
      end

      def onKeyDown(key, repeat, _flags, view)
        return lock_key(key, repeat, view) unless key == 8 # Backspace
        @sketch.undo
        lock_done
        tell
        view.invalidate
        true
      end

      def onKeyUp(key, _repeat, _flags, view)
        lock_key_up(key, view)
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo
        lock_done
        return view.model.select_tool(nil) if @sketch.empty? && @sketch.clicks.empty?
        @sketch.clicks.empty? ? @sketch.clear : @sketch.clicks.clear
        tell
        view.invalidate
      end

      TITLES = { 'line' => 'Straight Sides', 'rectangle' => 'Rectangle', 'polygon' => 'Polygon', 'circle' => 'Circle', 'arc' => 'Arc',
                 'tangent' => 'Tangent Arc', 'curve' => 'Smooth Curve', 'pick_edges' => 'Pick Edges', 'pick_line' => 'Pick a Property Line',
                 'pick_face' => 'Pick a Face' }.freeze

      def getMenu(menu)
        TITLES.each do |key, title|
          item = menu.add_item(title) { change_shape(key, @sketch.settings) }
          menu.set_validation_proc(item) { @shape == key ? MF_CHECKED : MF_ENABLED }
        end
        menu.add_separator
        view = Sketchup.active_model.active_view
        menu.add_item('Take Back the Last Step') { onKeyDown(8, 1, 0, view) } unless @sketch.points.empty?
        menu.add_item('Finish') { onReturn(view) } if @sketch.points.size > 1
        menu.add_item('Cancel') { Sketchup.active_model.select_tool(nil) }
      end

      # Typed sizes.
      def onUserText(text, view)
        attempt(view) { add(typed(text.to_s.strip)) }
      end

      def typed(text)
        from = @sketch.clicks.last || @sketch.points.last
        raise ArgumentError, 'Click a point first' unless from
        toward = @mouse || [from[0] + 1, from[1]]
        parts = text.split(/\s*;\s*|\s*<\s*/)
        if @shape == 'rectangle'
          w, d = text.split(/\s*[;x]\s*|,\s*/i).map { |t| SurveyMath.number(t) }
          raise ArgumentError, 'Type the size like 20,15' unless w && d && w > 0 && d > 0
          return [from[0] + (toward[0] < from[0] ? -w : w), from[1] + (toward[1] < from[1] ? -d : d)]
        end
        size = SurveyMath.number(parts[0])
        raise ArgumentError, "Not a length: #{text}" unless size && size > 0
        return SurveyMath.offset(from, SurveyMath.parse_bearing(parts[1]), size) if parts[1]
        return arc_point(size, toward) if @shape == 'arc' && @sketch.needed - @sketch.clicks.size == 1
        far = SurveyMath.distance(from, toward)
        return [from[0] + lock.way[0] * size, from[1] + lock.way[1] * size] if far < 1e-6 && lock.way
        raise ArgumentError, 'Point the mouse in a direction first' if far < 1e-6
        [from[0] + (toward[0] - from[0]) / far * size, from[1] + (toward[1] - from[1]) / far * size]
      end

      # The middle of the arc with this radius, on the side of the mouse.
      def arc_point(radius, toward)
        a, b = [@sketch.points.last, *@sketch.clicks].compact.last(2)
        half = SurveyMath.distance(a, b) / 2.0
        raise ArgumentError, format('The radius must be at least %.3f m', half) if radius < half
        rise = radius - Math.sqrt(radius * radius - half * half)
        n = [-(b[1] - a[1]) / (2 * half), (b[0] - a[0]) / (2 * half)]
        side = (toward[0] - a[0]) * n[0] + (toward[1] - a[1]) * n[1] < 0 ? -1 : 1
        [(a[0] + b[0]) / 2.0 + n[0] * rise * side, (a[1] + b[1]) / 2.0 + n[1] * rise * side]
      end

      # --- picking from the model ------------------------------------------------------

      # What the mouse is on: [entity, transformation] or nil.
      def under(view, x, y)
        helper = view.pick_helper
        helper.do_pick(x, y, PICK_PIXELS)
        (0...helper.count).each do |i|
          path = helper.path_at(i)
          next if @shape != 'pick_line' && Tools.text?(path)
          tr = helper.transformation_at(i)
          case @shape
          when 'pick_line'
            at = path.rindex { |e| e.is_a?(Sketchup::Group) && e.get_attribute(Builder::DICT, 'kind') == 'property_line' }
            return [path[at], path[0..at].map(&:transformation).inject(:*)] if at
          when 'pick_face' then return [path.last, tr] if path.last.is_a?(Sketchup::Face)
          else return [path.last, tr] if path.last.is_a?(Sketchup::Edge)
          end
        end
        nil
      end

      def take(found)
        return UI.beep unless found
        entity, tr = found
        @sketch.clear if @sketch.closed # picking again starts a new outline
        case @shape
        when 'pick_line'
          raise ArgumentError, Builder::OPEN_LINE unless entity.get_attribute(Builder::DICT, 'closed')
          data = JSON.parse(entity.get_attribute(Builder::DICT, 'boundary'))
          corners = data['points'].map { |p| Geom::Point3d.new(*p).transform(tr) }
          mirrored = (tr.xaxis * tr.yaxis) % tr.zaxis < 0
          @sketch.append(corners.map { |p| flat(p) }, mirrored ? data['bulges'].map { |b| -b } : data['bulges'], true)
          @source = [corners]
          @linked = [entity, @sketch.points.map(&:dup), @sketch.bulges.dup]
        when 'pick_face'
          corners = entity.outer_loop.vertices.map { |v| v.position.transform(tr) }
          raise ArgumentError, 'That face is upright' if entity.normal.z.to_f.abs < 1e-3 && tr.zaxis.z.to_f.abs > 0.999
          @sketch.append(corners.map { |p| flat(p) }, [0.0] * corners.size, true)
          @source = [corners]
        else
          points, closed = chain(entity)
          points = points.map { |v| flat(v.position.transform(tr)) }
          points = points.each_with_index.reject { |p, i| i > 0 && SurveyMath.distance(p, points[i - 1]) < 1e-4 }.map(&:first)
          raise ArgumentError, 'That edge is upright' if points.size < 2
          @sketch.append(points, [0.0] * (closed ? points.size : points.size - 1), closed)
        end
        tell
        Dialog.sketch_done if @purpose == 'new' && @sketch.closed && !Dialog.open?
      end

      # The line that was picked, if the outline is still just that.
      def linked_line
        return nil unless @linked && @linked[0].valid?
        @linked[0] if @linked[1] == @sketch.points && @linked[2] == @sketch.bulges
      end

      # The run of edges through one edge, up to where edges branch or end.
      def chain(edge)
        path = [edge.start, edge.end]
        used = { edge => true }
        2.times do
          loop do
            v = path.last
            more = v.edges.reject { |e| used[e] }
            break unless v.edges.size == 2 && more.size == 1
            used[more[0]] = true
            nxt = more[0].other_vertex(v)
            return [path, true] if nxt == path.first
            path << nxt
          end
          path.reverse!
        end
        [path, false]
      end

      # --- drawing -----------------------------------------------------------------------

      def getExtents
        box = Geom::BoundingBox.new
        box.add(@group.bounds) if @group && @group.valid?
        @sketch.points.each { |p| box.add(world(p)) }
        box.add(world(@mouse)) if @mouse
        box
      end

      def draw(view)
        Guide.draw(view)
        return if @group && !@group.valid?
        view.line_width = 3
        points = @sketch.points
        if points.size > 1
          line = SurveyMath.outline(points, @sketch.bulges, @sketch.closed).map { |p| world(p) }
          line << line[0] if @sketch.closed
          view.drawing_color = 'blue'
          view.draw(GL_LINE_STRIP, line)
        end
        fill(view) if @sketch.closed
        view.draw_points(points.map { |p| world(p) }, 7, 2, 'blue') unless points.empty?
        draw_trial(view)
        bad = @sketch.crossings
        view.draw_points(bad.map { |p| world(p) }, 14, 4, 'red') unless bad.empty?
        draw_hover(view) if @hover && @hover[0].valid?
        @ip.draw(view) if @ip.valid? && !PICKS.include?(@shape)
      end

      # Shades a closed outline, so that it stands out from the lines below it.
      def fill(view)
        key = [@sketch.points, @sketch.bulges]
        if @filled != key
          @filled = key
          @shade = begin
            made = TopoEdit.flat(*key) { |_x, _y| 0.0 }
            made['triangles'].flat_map { |t| t.map { |i| made['points'][i][0, 2] } }
          rescue ArgumentError # crosses itself, or too small
            nil
          end
        end
        return unless @shade
        view.drawing_color = Sketchup::Color.new(28, 126, 214, 90)
        view.draw(GL_TRIANGLES, @shade.map { |p| world(p) })
      end

      def draw_trial(view)
        return if @mouse.nil? || PICKS.include?(@shape) || @sketch.closed || @shape == 'fillet'
        part = begin
          @sketch.trial(@mouse)
        rescue ArgumentError
          nil
        end
        return unless part && part['points'].size > 1
        line = SurveyMath.outline(part['points'], part['bulges'], part['closed']).map { |p| world(p) }
        line << line[0] if part['closed']
        draw_lock(view)
        view.line_width = lock_width(3)
        view.drawing_color = lock_color('orange')
        view.draw(GL_LINE_STRIP, line)
      end

      def draw_hover(view)
        entity, tr = @hover
        points = case entity
                 when Sketchup::Edge then [entity.start, entity.end].map { |v| v.position.transform(tr) }
                 when Sketchup::Face
                   loop = entity.outer_loop.vertices.map { |v| v.position.transform(tr) }
                   loop + [loop[0]]
                 else
                   line = JSON.parse(entity.get_attribute(Builder::DICT, 'outline')).map { |p| Geom::Point3d.new(*p).transform(tr) }
                   line + [line[0]]
                 end
        view.line_width = 5
        view.drawing_color = 'orange'
        view.draw(GL_LINE_STRIP, points)
      end
    end

    # Moves, adds and removes corners of the outline of a toposolid.
    class EditOutline
      include Locking
      prepend Held

      attr_reader :corners, :bulges, :chosen

      def initialize(group)
        @group = group
        read
      end

      def stored
        @group.get_attribute(Builder::DICT, 'topo')
      end

      def closed?
        true
      end

      # Numbers of the sides.
      def sides
        (0...(closed? ? @corners.size : @corners.size - 1)).to_a
      end

      def read
        @text = stored
        @data = Builder.topo_data(@group)
        @heights = {}
        sketch = TopoEdit.sketch_of(@data)
        @corners = sketch['points'].map { |p| p.map(&:to_f) }
        @bulges = sketch['bulges'].map(&:to_f)
        @hover = @chosen = @edge = @drag = @grab = nil
      end

      def tool_name
        'edit_outline'
      end

      def activate
        Dialog.tool_changed(tool_name)
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Guide.say "Drag a side to move it, or a corner. The dot in the middle of a side makes a new corner. Delete takes away what you clicked.#{more_help} Esc to finish."
        Sketchup.vcb_label = @edge ? 'Move by (m)' : 'Move by E,N (m)'
        view.invalidate
      end

      def more_help
        ' Arrow keys or Shift lock the direction of a corner.'
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def enableVCB?
        true
      end

      # Looked up for every corner while the mouse moves, so they are kept.
      def height(p)
        @heights = {} if @heights.size > 5000
        @heights[[p[0].round(2), p[1].round(2)]] ||= Tin.elevation_at(p[0], p[1], @data['points'], @data['triangles'])
      end

      def world(p)
        Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, (height(p) + 0.02) * Builder::M).transform(@group.transformation)
      end

      alias lock_world world

      def lock_plan(point)
        q = point.transform(@group.transformation.inverse)
        [Tools.metres(q.x), Tools.metres(q.y)]
      end

      # A corner moves away from where it was.
      def lock_start
        @drag ? @start : @chosen && @corners[@chosen]
      end

      def lock_sides
        return [] unless @chosen
        n = @corners.size
        near = [[(@chosen + 1) % n, @chosen], [@chosen - 1, (@chosen - 1) % n]].select { |_, side| sides.include?(side) && @bulges[side].abs < 1e-9 }
        near.map { |i, _| [@corners[i], lock_start] }
      end

      def middle(i)
        Outline.middle(@corners, @bulges, i)
      end

      # [:corner, i], [:middle, i], [:side, i] or nil
      def under(view, x, y)
        Outline.under(@corners, @bulges, sides, x, y, PICK_PIXELS) do |p|
          s = view.screen_coords(world(p))
          [s.x.to_f, s.y.to_f]
        end
      end

      # Position on the level plane through a corner.
      def on_plane(view, x, y, corner)
        eye, dir = view.pickray(x, y)
        back = @group.transformation.inverse
        a = eye.transform(back)
        b = eye.offset(dir, 1000.0).transform(back)
        drop = b.z.to_f - a.z.to_f
        return nil if drop.abs < 1e-6
        t = (height(corner) * Builder::M - a.z.to_f) / drop
        [Tools.metres(a.x.to_f + (b.x.to_f - a.x.to_f) * t), Tools.metres(a.y.to_f + (b.y.to_f - a.y.to_f) * t)]
      end

      def onMouseMove(flags, x, y, view)
        return view.model.select_tool(nil) unless @group.valid?
        lock_seen(flags, x, y)
        read if stored != @text # after Undo
        if @drag
          p = on_plane(view, x, y, @start)
          @corners[@drag] = steer(view, p, true) if p
        elsif @grab
          drag_side(on_plane(view, x, y, @before[@edge]))
        else
          @hover = under(view, x, y)
          @cursor = @edge && on_plane(view, x, y, @corners[@edge])
          @lock_aim = on_plane(view, x, y, lock_start) if lock_start
        end
        view.invalidate
      end

      def drag_side(p)
        return unless p
        @corners = Outline.slide(@before, @bulges, @edge, Outline.aside(@before, @edge, p) - Outline.aside(@before, @edge, @grab), closed?)
      rescue ArgumentError # as far as it goes
        nil
      end

      def onLButtonDown(_flags, x, y, view)
        return view.model.select_tool(nil) unless @group.valid?
        kind, i = under(view, x, y)
        @chosen = @edge = nil
        return other(view, x, y) unless kind
        if kind == :side
          @edge = i
          @before = @corners.map(&:dup)
          @grab = on_plane(view, x, y, @corners[i])
        else
          if kind == :middle
            @corners, @bulges = Outline.with_middle(@corners, @bulges, i)
            i += 1
          end
          @chosen = @drag = i
          @start = @corners[i].dup
        end
        resume(view)
      end

      # Nothing of this outline is there.
      def other(view, _x, _y)
        resume(view)
      end

      def onLButtonUp(_flags, _x, _y, view)
        moved = @drag ? SurveyMath.distance(@start, @corners[@drag]) > 1e-4 : @grab && @before != @corners
        side = !@grab.nil?
        @drag = @grab = nil
        return unless moved
        lock_done
        apply(view, side ? 'Move Side' : 'Move Corner')
      end

      def onUserText(text, view)
        return type_side(text, view) if @edge
        e, n = text.to_s.split(/\s*;\s*|,\s*/).map { |t| SurveyMath.number(t) }
        return Dialog.tell('Click a side or a corner first') unless @chosen
        e, n = locked_move(e) if e && n.nil? && lock.way
        return Dialog.tell('Type the move like 2.5,-1, or lock a direction with an arrow key and type a distance') unless e && n
        lock_done
        @corners[@chosen] = [@corners[@chosen][0] + e, @corners[@chosen][1] + n]
        apply(view)
      end

      # A typed distance for the chosen side, towards the mouse.
      def type_side(text, view)
        size = SurveyMath.number(text.to_s.strip.sub(/\s*m\z/i, ''))
        return Dialog.tell("Not a number: #{text}") unless size
        back = @cursor && Outline.aside(@corners, @edge, @cursor) < 0
        @corners = Outline.slide(@corners, @bulges, @edge, back ? -size : size, closed?)
        apply(view, 'Move Side')
      rescue ArgumentError => e
        Dialog.tell(e.message)
      end

      # A typed distance in the locked direction, towards the mouse.
      def locked_move(size)
        from = lock_start
        back = @lock_aim && (@lock_aim[0] - from[0]) * lock.way[0] + (@lock_aim[1] - from[1]) * lock.way[1] < 0
        lock.way.map { |v| v * (back ? -size : size) }
      end

      def onKeyUp(key, _repeat, _flags, view)
        lock_key_up(key, view)
      end

      def onKeyDown(key, repeat, _flags, view)
        return lock_key(key, repeat, view) unless [46, 8].include?(key) && (@chosen || @edge) # Delete, Backspace
        begin
          return true if @edge && take_side(view)
          @corners, @bulges = @edge ? Outline.without_side(@corners, @bulges, @edge, closed?) : Outline.without_corner(@corners, @bulges, @chosen, closed?)
          side = @edge
          @chosen = @edge = nil
          apply(view, side ? 'Remove Side' : 'Remove Corner')
        rescue ArgumentError => e
          Dialog.tell(e.message)
        end
        true
      end

      # Ground has no open outline: there the neighbours join.
      def take_side(_view)
        false
      end

      def apply(view, _title = nil)
        chosen = @chosen && @corners[@chosen]
        edge = @edge
        Actions.change_ground(@group, 'Edit Outline') do |data|
          Follow.release(@group) # it has an outline of its own from now on
          TopoEdit.reshape(data, @corners, @bulges)
        end
        read
        @chosen = @corners.index(chosen)
        @edge = edge
      rescue ArgumentError => e
        read
        Dialog.tell(e.message)
      ensure
        view.invalidate
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo
        lock_done
        return view.model.select_tool(nil) unless @drag || @grab
        read # as it was
        view.invalidate
      end

      def getExtents
        box = Geom::BoundingBox.new
        return box unless @group.valid?
        box.add(@group.bounds)
        @corners.each { |p| box.add(world(p)) }
        box
      end

      def draw(view)
        Guide.draw(view)
        return unless @group.valid?
        line = SurveyMath.outline(@corners, @bulges, closed?).map { |p| world(p) }
        view.line_width = 3
        view.drawing_color = 'blue'
        view.draw(GL_LINE_STRIP, closed? ? line + [line[0]] : line)
        draw_side(view, @edge, 'red') if @edge
        draw_side(view, @hover[1], 'orange') if @hover && @hover[0] == :side && @hover[1] != @edge && @hover[1] < @corners.size
        view.draw_points(sides.map { |i| world(middle(i)) }, 6, 1, 'gray')
        view.draw_points(@corners.map { |p| world(p) }, 10, 2, 'blue')
        view.draw_points([world(@corners[@chosen])], 13, 2, 'red') if @chosen
        draw_lock(view)
        return if @hover.nil? || @hover[0] == :side || @hover[1] >= @corners.size
        spot = @hover[0] == :corner ? @corners[@hover[1]] : middle(@hover[1])
        view.draw_points([world(spot)], 13, 2, 'orange') if spot
      end

      def draw_side(view, i, color)
        view.line_width = 6
        view.drawing_color = color
        view.draw(GL_LINE_STRIP, SurveyMath.segment_points(@corners[i], @corners[(i + 1) % @corners.size], @bulges[i]).map { |p| world(p) })
      end
    end

    # The same for a property line, open or closed.
    class EditLine < EditOutline
      def stored
        [@group.get_attribute(Builder::DICT, 'boundary'), @group.get_attribute(Builder::DICT, 'closed')]
      end

      def closed?
        @text[1] == true
      end

      def tool_name
        'edit_line'
      end

      def read
        @text = stored
        data = JSON.parse(@text[0])
        @level = data['points'][0][2] / Builder::M
        @corners = data['points'].map { |p| [p[0] / Builder::M, p[1] / Builder::M] }
        @bulges = @corners.each_index.map { |i| (data['bulges'][i] || 0.0).to_f }
        @hover = @chosen = @edge = @drag = @grab = nil
      end

      def height(_p)
        @level
      end

      def more_help
        ' Click another lot to edit that one.'
      end

      # Only that side goes, unless the person wants the lot to stay closed.
      def take_side(view)
        return false if closed? && Actions.join_sides?
        parts = Actions.take_side(@group, @edge)
        read
        Dialog.tell(parts.size > 1 ? Actions.told_apart(parts) : 'Side taken away. The other sides stayed where they were. To close the line again, use Draw Lot and click its orange dots.')
        view.invalidate
        true
      end

      def getMenu(menu)
        item = menu.add_item('Join Neighbours When a Side Is Deleted') { Actions.set_join_sides('on' => !Actions.join_sides?) }
        menu.set_validation_proc(item) { Actions.join_sides? ? MF_CHECKED : MF_UNCHECKED }
        menu.add_separator
        menu.add_item('Done') { Sketchup.active_model.select_tool(nil) }
      end

      def other(view, x, y)
        return super unless Tools.edit_other(view, x, y, @group)
      end

      # The sides that change, with the lengths they get.
      def draw(view)
        super
        return unless @group.valid? && (@chosen || @edge)
        n = @corners.size
        around = (@edge ? [@edge - 1, @edge, @edge + 1] : [@chosen - 1, @chosen]).map { |i| closed? ? i % n : i }.uniq & sides
        around.each do |i|
          a, b = [i, (i + 1) % @corners.size].map { |k| world(@corners[k]) }
          text = format('%.2f m', a.distance(b).to_f / Builder::M)
          view.draw_text(view.screen_coords(world(middle(i))), text, Tools.text_style('red', 12, true))
        end
      end

      def apply(view, title = 'Move Corner')
        chosen = @chosen && @corners[@chosen].dup
        edge = @edge
        Actions.move_corners(@group, @corners, @bulges, closed?, @level, title)
        read
        @edge = edge
        @chosen = chosen && @corners.index { |p| SurveyMath.distance(p, chosen) < 1e-6 }
      rescue ArgumentError => e
        read
        Dialog.tell(e.message)
      ensure
        view.invalidate
      end
    end

    # Click the two ends of a slope arrow on the ground.
    class SlopeArrow
      include LockingPoints

      def initialize(group, &done)
        @group = group
        @done = done
        @ip = Sketchup::InputPoint.new
      end

      def activate
        Dialog.tool_changed('slope')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Guide.say @first ? "Click where the slope ends. #{KEYS_HINT}" : 'Click where the slope starts.'
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def lock_start
        @first && lock_plan(@first)
      end

      def onKeyDown(key, repeat, _flags, view)
        lock_key(key, repeat, view)
      end

      def onKeyUp(key, _repeat, _flags, view)
        lock_key_up(key, view)
      end

      def onMouseMove(flags, x, y, view)
        lock_seen(flags, x, y)
        @ip.pick(view, x, y)
        @at = steer_point(view, @ip)
        view.tooltip = @ip.tooltip
        view.invalidate
      end

      def onLButtonDown(flags, x, y, view)
        return view.model.select_tool(nil) unless @group.valid?
        onMouseMove(flags, x, y, view)
        unless @first
          @first = @at
          return resume(view)
        end
        ends = [@first, @at].map do |p|
          q = p.transform(@group.transformation.inverse)
          [Tools.metres(q.x), Tools.metres(q.y)]
        end
        @done.call(*ends)
        view.model.select_tool(nil)
      rescue ArgumentError => e
        @first = nil
        resume(view)
        Dialog.tell(e.message)
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo
        lock_done
        return view.model.select_tool(nil) unless @first
        @first = nil
        resume(view)
      end

      def getExtents
        box = Geom::BoundingBox.new
        box.add(@group.bounds) if @group.valid?
        box
      end

      def draw(view)
        Guide.draw(view)
        @ip.draw(view) if @ip.valid?
        return unless @first && @at
        draw_lock(view)
        view.line_width = lock_width(4)
        view.drawing_color = lock_color('orange')
        view.draw(GL_LINES, [@first, @at])
      end
    end

    # Click edges or faces, such as those of a slab, that the ground must meet.
    class PickSupport < SketchTool
      def initialize(group, &done)
        @done = done
        super('support', 'pick_face', {}, group)
      end

      def change_shape(*) end

      def activate
        Dialog.tool_changed('support')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Guide.say 'Click a face or an edge, such as the underside of a slab. The ground follows it. Esc to finish.'
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def under(view, x, y)
        helper = view.pick_helper
        helper.do_pick(x, y, PICK_PIXELS)
        (0...helper.count).each do |i|
          path = helper.path_at(i)
          next if path.include?(@group) || Tools.text?(path)
          return [path.last, helper.transformation_at(i)] if path.last.is_a?(Sketchup::Face) || path.last.is_a?(Sketchup::Edge)
        end
        nil
      end

      def onMouseMove(_flags, x, y, view)
        @hover = under(view, x, y)
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        attempt(view) do
          found = under(view, x, y)
          next UI.beep unless found
          entity, tr = found
          points = (entity.is_a?(Sketchup::Face) ? entity.outer_loop.vertices : [entity.start, entity.end]).map do |v|
            p = v.position.transform(tr).transform(@group.transformation.inverse)
            [Tools.metres(p.x), Tools.metres(p.y), Tools.metres(p.z)]
          end
          @done.call(points, entity.is_a?(Sketchup::Face))
        end
      end

      def onReturn(view)
        view.model.select_tool(nil)
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2
      end

      def getExtents
        box = Geom::BoundingBox.new
        box.add(@group.bounds) if @group.valid?
        box
      end

      def draw(view)
        Guide.draw(view)
        draw_hover(view) if @hover && @hover[0].valid?
      end
    end
  end
end
