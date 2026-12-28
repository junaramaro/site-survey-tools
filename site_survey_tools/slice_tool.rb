# encoding: UTF-8
# frozen_string_literal: true

# Slicing a parcel into lots with the mouse.
module SiteSurveyTools
  module Tools
    # mode 'slice':  two clicks cut a lot, or all lots the line crosses.
    # mode 'change': drag a line to move it, drag its end to turn it, Delete removes
    #                it. Click a lot and type its area.
    class Slicer
      prepend Held
      include Locking

      class << self
        attr_writer :active

        # The tool in use, if it belongs to the model on screen.
        def active
          @active if @active && @active.model == Sketchup.active_model
        end
      end

      CLOSE = 10 # pixels
      SQUARE = 1.5 # degrees

      attr_reader :mode, :line, :lot, :plan, :lots, :frame, :model

      # work: see Actions.slicing
      def initialize(work, mode, all)
        @ip = Sketchup::InputPoint.new
        @model = Sketchup.active_model
        @mode = mode == 'change' ? 'change' : 'slice'
        @all = all
        use(work)
      end

      def set(mode, all)
        @all = all
        mode = mode == 'change' ? 'change' : 'slice'
        reset unless mode == @mode
        @mode = mode
        changed
      end

      def reset
        @line = @lot = @hover = @first = @drag = @trial = @outer = nil
        lock_done
      end

      def use(work)
        @work = work
        @frame = work['frame']
        @lots, slices = Slices.evaluate(work['plan'])
        @plan = work['plan'].merge('slices' => slices)
        @text = work['sub'] && work['sub']['box'] && work['sub']['box'].get_attribute(Builder::DICT, 'plan')
        @entity ||= work['entity']
        @first = @drag = @trial = @hover = nil
        @seen = Slices.visible(@plan, @lots)
        @line = nil unless @seen.key?(@line)
        @outer = nil if @outer && @outer[1] >= @plan['points'].size
        parcel = @work['sub'] && Builder.parcel_line(@plan)
        # The outline of a lot that was divided again belongs to the other subdivision.
        @rim = !@work['sub'].nil? && !(parcel && Builder.lot_data(parcel))
        @lot = nil unless @lots.key?(@lot)
      end

      # Reads the selected subdivision again.
      def reload
        use(Actions.slicing)
        changed
      end

      # Notices changes from elsewhere, such as Undo. False if nothing is left.
      def ready?
        box = @work['sub'] && @work['sub']['box']
        return true if box.nil? || (box.valid? && box.get_attribute(Builder::DICT, 'plan') == @text)
        # The first slice was undone: go on with the parcel.
        Actions.select_only([@entity]) if !box.valid? && @entity && @entity.valid?
        use(Actions.slicing)
        true
      rescue ArgumentError
        false
      end

      def activate
        Slicer.active = self
        changed
      end

      def deactivate(view)
        Slicer.active = nil if Slicer.active == self
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def resume(view)
        status
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def enableVCB?
        true
      end

      def changed
        Dialog.tool_changed('slicer', @mode)
        Dialog.slicer_changed({ 'line' => !@line.nil?, 'lot' => @lot, 'all' => @all, 'outer' => @outer && @outer[0].to_s, 'joins' => joins })
        status
        Sketchup.active_model.active_view.invalidate
      end

      # What taking the chosen line out would do, before it is done.
      def joins
        return nil unless @line && @plan['slices'].size <= Slices::TIDY
        after = Slices.evaluate(Slices.remove(@plan, @line))[0]
        kept = after.keys.select { |id| (after[id]['area'] - @lots[id]['area']).abs > 0.005 }
        names = (@work['sub'] || {})['lots'] || {}
        called = ->(id) { names[id] && names[id].valid? ? names[id].name : "Lot #{id}" }
        gone = (@lots.keys - after.keys).map(&called).join(', ')
        "Remove this line: #{gone} goes, and #{kept.map(&called).join(', ')} gets its land."
      rescue ArgumentError => e
        e.message
      end

      def status
        if @mode == 'slice'
          Guide.say @first ? "Click where the slice ends. Esc to start again. #{KEYS_HINT}" : 'Click where the slice starts. Type a distance to measure along a side from its corner.'
          Sketchup.vcb_label = "From corner (#{Units.name})"
        else
          Guide.say @rim ? 'Drag any line: between lots, or a side or corner around them. Drag an end to turn a line. Delete removes it. Click a lot to type its area.' : 'Drag a line to move it, or its end to turn it. Delete removes it. Click a lot to type its area.'
          corner = @outer && @outer[0] == :corner
          Sketchup.vcb_label = corner ? "Move by E,N (#{Units.name})" : (@line || @outer ? "Move by (#{Units.name})" : "Area (#{Units.area_name})")
          Sketchup.vcb_value = (@lot && @line.nil? && @outer.nil?) ? Units.area_number(@lots[@lot]['area']) : ''
        end
      end

      # --- places ------------------------------------------------------------------

      def world(p)
        Builder.plan_point(@plan, p).transform(@frame)
      end

      def screen(view, p)
        s = view.screen_coords(world(p))
        [s.x.to_f, s.y.to_f]
      end

      # Place under the mouse on the plane of the parcel, in the plan.
      def on_plane(view, x, y)
        back = @frame.inverse
        eye, dir = view.pickray(x, y)
        a = eye.transform(back)
        b = eye.offset(dir, 1000.0).transform(back)
        drop = b.z.to_f - a.z.to_f
        return nil if drop.abs < 1e-6
        t = (@plan['z'] - a.z.to_f) / drop
        [Tools.metres(a.x.to_f + (b.x.to_f - a.x.to_f) * t), Tools.metres(a.y.to_f + (b.y.to_f - a.y.to_f) * t)]
      end

      alias lock_world world

      def lock_plan(point)
        q = point.transform(@frame.inverse)
        [Tools.metres(q.x), Tools.metres(q.y)]
      end

      # A slice starts at the first click; a line that is turned, at its other end.
      def lock_start
        return @first && @first[:at] if @mode == 'slice'
        return @drag[:start] if @drag && @drag[:start]
        @plan['slices'][@line][@drag[:end] == 'a' ? 'b' : 'a'] if @drag && @drag[:end]
      end

      def lock_sides
        lines = @plan['slices'].each_with_index.reject { |s, i| !Slices.line?(s) || (@drag && i == @line) }.map { |s, _| [s['a'], s['b']] }
        lines + [@first && @first[:side]].compact
      end

      # Corners and straight sides of all lots.
      def corners
        @lots.values.flat_map { |l| l['points'] }.uniq
      end

      def sides
        @lots.values.flat_map do |l|
          l['points'].each_index.reject { |i| l['bulges'][i].abs > 1e-9 }.map { |i| [l['points'][i], l['points'][(i + 1) % l['points'].size]] }
        end
      end

      # { :at, :side } where a click would land: on a corner, on a side, on
      # something else in the model, or free.
      def snap(view, x, y)
        corner = corners.min_by { |p| Math.hypot(*screen(view, p).zip([x, y]).map { |a, b| a - b }) }
        return { at: corner, corner: true } if Math.hypot(*screen(view, corner).zip([x, y]).map { |a, b| a - b }) < CLOSE
        plane = on_plane(view, x, y)
        near = sides.map { |a, b| [TopoEdit.to_segment(x, y, screen(view, a), screen(view, b)), a, b] }.min_by(&:first)
        if near && near[0] < CLOSE && plane
          at = TopoEdit.onto(plane, near[1], near[2])[0, 2]
          return { at: at, side: near[1, 2] }
        end
        @ip.pick(view, x, y)
        if @ip.valid? && @ip.degrees_of_freedom < 2
          q = @ip.position.transform(@frame.inverse)
          return { at: [Tools.metres(q.x), Tools.metres(q.y)] }
        end
        plane && { at: plane }
      end

      # Turns the slice square or parallel to the side it starts on, to another slice
      # or to an axis, when it nearly is.
      def straighten(point)
        a = @first[:at]
        length = SurveyMath.distance(a, point)
        return point if length < 0.05
        ways = [['red', lock_axis(0)], ['green', lock_axis(1)]].select(&:last)
        lock_sides.map { |p, q| Lock.unit(p, q) }.compact.each { |w| ways += [['along', w], ['square', [-w[1], w[0]]]] }
        now = Lock.unit(a, point)
        # The sine of the angle between.
        name, way = ways.min_by { |_, w| (now[0] * w[1] - now[1] * w[0]).abs }
        return point if way.nil? || (now[0] * way[1] - now[1] * way[0]).abs > Math.sin(SQUARE * Math::PI / 180.0)
        @lock_near = [name, way]
        Lock.onto(a, way, point)
      end

      # --- events ------------------------------------------------------------------

      def attempt(view)
        yield
      rescue ArgumentError => e
        Dialog.tell(e.message)
      ensure
        view.invalidate
      end

      def onMouseMove(flags, x, y, view)
        return view.model.select_tool(nil) unless ready?
        lock_seen(flags, x, y)
        if @mode == 'slice'
          aim(view, x, y)
        elsif @drag && flags & MK_LBUTTON != 0
          drag(view, x, y)
        else
          @drag = @trial = nil
          @hover = under(view, x, y)
          @cursor = on_plane(view, x, y)
        end
        view.invalidate
      end

      def aim(view, x, y)
        @hover = snap(view, x, y)
        return unless @hover
        @lock_edge = @hover[:side] if @hover[:side]
        @lock_near = nil
        if @first
          @lock_aim = @hover[:at]
          if lock.way
            @hover[:at] = Lock.onto(@first[:at], lock.way, @hover[:at])
            @hover.delete(:corner)
          elsif !@hover[:corner]
            @hover[:at] = straighten(@hover[:at])
          end
        end
        Sketchup.vcb_value = @hover[:side] ? Units.number(from_corner(@hover)[0], 3) : ''
      end

      # Distance to the nearer corner of the side, and that corner first.
      def from_corner(hover)
        ends = hover[:side].sort_by { |p| SurveyMath.distance(p, hover[:at]) }
        [SurveyMath.distance(ends[0], hover[:at]), *ends]
      end

      def onLButtonDown(_flags, x, y, view)
        return view.model.select_tool(nil) unless ready?
        attempt(view) do
          if @mode == 'slice'
            aim(view, x, y)
            place(@hover) if @hover
          else
            grab(view, x, y)
          end
        end
      end

      def place(spot)
        if @first.nil?
          @first = spot
          return status
        end
        return if SurveyMath.distance(@first[:at], spot[:at]) < Slices::SMALL
        a = @first[:at]
        @first = nil
        lock_done
        save(Slices.add(@plan, a, spot[:at], @all), 'Slice Lot')
      end

      def save(plan, title)
        if Slices.whole?(plan) && @work['sub']
          # Without lines it is the undivided property line again.
          line = Actions.clear_subdivision(@work['sub'], title)[0]
          return @model.select_tool(nil) unless line # it was made from a face
          @entity = line
        else
          Actions.save_plan(@work, plan, title)
        end
        use(Actions.slicing)
        changed
      end

      # What is under the mouse when changing: { :line, :end } or { :lot }.
      def under(view, x, y)
        if @line
          s = @plan['slices'][@line]
          tip = %w[a b].find { |k| Math.hypot(*screen(view, s[k]).zip([x, y]).map { |p, q| p - q }) < CLOSE }
          return { line: @line, end: tip } if tip
        end
        best = @seen.map { |i, list| [list.map { |a, b| TopoEdit.to_segment(x, y, screen(view, a), screen(view, b)) }.min, i] }.min_by(&:first)
        return { line: best[1] } if best && best[0] < CLOSE
        rim = @rim && Outline.under(@plan['points'], @plan['bulges'], @plan['points'].each_index.to_a, x, y, CLOSE) { |q| screen(view, q) }
        return { outer: rim } if rim
        p = on_plane(view, x, y)
        lot = p && Slices.lot_at(@lots, p)
        lot && { lot: lot }
      end

      def grab(view, x, y)
        found = under(view, x, y) || {}
        @line = found[:line]
        @lot = found[:lot]
        @outer = found[:outer]
        return if found.empty? && Tools.edit_other(view, x, y, @work['sub'] && @work['sub']['box'])
        @drag = found.merge(from: on_plane(view, x, y)) if @line
        grab_outer(view, x, y) if @outer
        changed
      end

      # A side or corner of the outline around the lots.
      def grab_outer(view, x, y)
        kind, i = @outer
        base = @plan
        if kind == :middle
          points, bulges = Outline.with_middle(@plan['points'], @plan['bulges'], i)
          base = @plan.merge('points' => points, 'bulges' => bulges)
          i += 1
          @outer = [:corner, i]
        end
        @drag = { from: on_plane(view, x, y), base: base }
        @drag[:start] = base['points'][i] unless kind == :side
      end

      # The plan with its outline changed. Lines between lots grow or shrink with it.
      def drag_outer(view, x, y)
        base = @drag[:base]
        kind, i = @outer
        points = base['points'].dup
        if kind == :side
          p = on_plane(view, x, y) || (return @trial)
          points = Outline.slide(points, base['bulges'], i, Outline.aside(points, i, p) - Outline.aside(points, i, @drag[:from]))
        else
          spot = on_plane(view, x, y) || (return @trial)
          points[i] = steer(view, spot, true)
        end
        Slices.checked(base.merge('points' => points))
      end

      def drag(view, x, y)
        s = @line && @plan['slices'][@line]
        @trial = begin
          if @outer
            drag_outer(view, x, y)
          elsif @drag[:end]
            spot = snap(view, x, y) || (return)
            at = steer(view, spot[:at], spot[:corner].nil? && spot[:side].nil?, spot[:side])
            ends = @drag[:end] == 'a' ? [at, s['b']] : [s['a'], at]
            Slices.replace(@plan, @line, *ends)
          else
            p = on_plane(view, x, y) || (return)
            Slices.slide(@plan, @line, aside(s, p) - aside(s, @drag[:from]))
          end
        rescue ArgumentError # as far as it goes
          @trial
        end
      end

      # How far p is to the left of a slice.
      def aside(slice, p)
        a = slice['a']
        b = slice['b']
        ((b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])) / SurveyMath.distance(a, b)
      end

      def onLButtonUp(_flags, _x, _y, view)
        trial = @trial
        turned = @drag && @drag[:end]
        moved = trial && (@outer.nil? || trial['points'] != @plan['points'])
        @drag = @trial = nil
        lock_done
        attempt(view) { @outer ? save_outer(trial) : save(trial, turned ? 'Turn Division Line' : 'Move Division Line') } if moved
      end

      def save_outer(plan, title = nil)
        Actions.sound('points' => plan['points'], 'bulges' => plan['bulges'], 'closed' => true)
        save(plan, title || (@outer && @outer[0] == :corner ? 'Move Corner' : 'Move Side'))
      end

      def onKeyUp(key, _repeat, _flags, view)
        lock_key_up(key, view)
      end

      def onKeyDown(key, repeat, _flags, view)
        return lock_key(key, repeat, view) unless [46, 8].include?(key) && @mode == 'change' && (@line || @outer) # Delete, Backspace
        attempt(view) { remove_line }
        true
      end

      def remove_line
        if @outer
          kind, i = @outer
          points, bulges = kind == :side ? Outline.without_side(@plan['points'], @plan['bulges'], i) : Outline.without_corner(@plan['points'], @plan['bulges'], i)
          plan = Slices.checked(@plan.merge('points' => points, 'bulges' => bulges))
          @outer = nil
          return save_outer(plan, kind == :side ? 'Remove Side' : 'Remove Corner')
        end
        index = @line
        @line = nil
        save(Slices.remove(@plan, index), 'Remove Division Line')
      end

      def getMenu(menu)
        { 'slice' => 'Slice', 'change' => 'Edit Lines' }.each do |key, title|
          item = menu.add_item(title) { set(key, @all) }
          menu.set_validation_proc(item) { @mode == key ? MF_CHECKED : MF_ENABLED }
        end
        menu.add_separator
        all = menu.add_item('Cut Every Lot the Line Crosses') { set(@mode, !@all) }
        menu.set_validation_proc(all) { @all ? MF_CHECKED : MF_ENABLED }
        menu.add_item('Remove This Line') { attempt(@model.active_view) { remove_line } } if @mode == 'change' && (@line || @outer)
        menu.add_item('Done') { @model.select_tool(nil) }
      end

      def onUserText(text, view)
        attempt(view) do
          next move_corner(text) if @mode == 'change' && @outer && @outer[0] == :corner
          value = @mode == 'change' && @line.nil? && @outer.nil? ? Units.read_area(text) : Units.read(text)
          raise ArgumentError, "Not a number: #{text}" unless value
          @mode == 'slice' ? measure(value) : change_by(value)
        end
      end

      # A typed move of a corner: east, north.
      def move_corner(text)
        e, n = text.to_s.split(/\s*;\s*|,\s*/).map { |t| Units.read(t) }
        raise ArgumentError, 'Type the move like 2.5,-1 (east, north)' unless e && n
        points = @plan['points'].dup
        i = @outer[1]
        points[i] = [points[i][0] + e, points[i][1] + n]
        save_outer(Slices.checked(@plan.merge('points' => points)))
      end

      # A typed distance along the side under the mouse.
      def measure(value)
        raise ArgumentError, 'Point at a straight side first, then type the distance from its corner' unless @hover && @hover[:side]
        _, near, far = from_corner(@hover)
        length = SurveyMath.distance(near, far)
        raise ArgumentError, format('That side is %.3f m long', length) unless value >= 0 && value <= length
        at = [0, 1].map { |k| near[k] + (far[k] - near[k]) * value / length }
        place(at: at, side: @hover[:side])
      end

      # A typed distance for the chosen line, towards the mouse; or an area for the
      # chosen lot.
      def change_by(value)
        if @line
          way = @cursor && aside(@plan['slices'][@line], @cursor) < 0 ? -1 : 1
          save(Slices.slide(@plan, @line, value * way), 'Move Division Line')
        elsif @outer
          i = @outer[1]
          way = @cursor && Outline.aside(@plan['points'], i, @cursor) < 0 ? -1 : 1
          save_outer(Slices.checked(@plan.merge('points' => Outline.slide(@plan['points'], @plan['bulges'], i, value * way))))
        elsif @lot
          save(Slices.change_area(@plan, @lot, value), 'Change Lot')
        else
          raise ArgumentError, 'Click a line or a lot first'
        end
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo: ready? notices
        lock_done
        return view.model.select_tool(nil) unless @first || @drag || @line || @lot || @outer
        if @first || @drag
          @first = @drag = @trial = nil
        else
          @line = @lot = @outer = nil
        end
        changed
      end

      # --- drawing -------------------------------------------------------------------

      def getExtents
        box = Geom::BoundingBox.new
        @plan['points'].each { |p| box.add(world(p)) }
        box
      end

      def draw(view)
        Guide.draw(view)
        return unless ready?
        draw_rim(view) if @mode == 'change' && @rim
        shown = @trial ? Slices.visible(@trial) : @seen
        shown.each do |i, pieces|
          chosen = @mode == 'change' && i == @line
          over = @mode == 'change' && @hover && @hover[:line] == i
          view.line_width = (chosen || over) ? 5 : 3
          view.drawing_color = chosen ? 'blue' : over ? 'orange' : 'black'
          view.draw(GL_LINES, pieces.flatten(1).map { |p| world(p) })
          view.draw_points((@trial || @plan)['slices'][i].values_at('a', 'b').map { |p| world(p) }, 10, 2, 'blue') if chosen
        end
        if @mode == 'slice'
          draw_aim(view)
        elsif @trial && @line
          draw_areas(view, Slices.evaluate(@trial)[0], @trial['slices'][@line].values_at('of', 'new'))
        elsif @lot
          ring = SurveyMath.outline(@lots[@lot]['points'], @lots[@lot]['bulges'], true).map { |p| world(p) }
          view.line_width = 4
          view.drawing_color = 'blue'
          view.draw(GL_LINE_STRIP, ring + [ring[0]])
        end
      end

      # The outline around the lots, with its corners and the dots that make new ones.
      def draw_rim(view)
        plan = @trial || @plan
        points, bulges = plan.values_at('points', 'bulges')
        ring = SurveyMath.outline(points, bulges, true).map { |p| world(p) }
        view.line_width = 2
        view.drawing_color = 'blue'
        view.draw(GL_LINE_STRIP, ring + [ring[0]])
        view.draw_points(points.each_index.map { |i| world(Outline.middle(points, bulges, i)) }, 6, 1, 'gray')
        view.draw_points(points.map { |p| world(p) }, 9, 2, 'blue')
        draw_outer(view, points, bulges, @hover[:outer], 'orange') if @hover && @hover[:outer] && !@drag
        return unless @outer
        draw_outer(view, points, bulges, @outer, 'red')
        n = points.size
        i = @outer[1]
        (@outer[0] == :side ? [i - 1, i, i + 1] : [i - 1, i]).map { |k| k % n }.uniq.each do |k|
          long = SurveyMath.distance(points[k], points[(k + 1) % n])
          view.draw_text(view.screen_coords(world(Outline.middle(points, bulges, k))), Units.length(long), Tools.text_style('red', 12, true))
        end
      end

      def draw_outer(view, points, bulges, what, color)
        kind, i = what
        return if i >= points.size
        return view.draw_points([world(kind == :corner ? points[i] : Outline.middle(points, bulges, i))], 13, 2, color) unless kind == :side
        view.line_width = 6
        view.drawing_color = color
        view.draw(GL_LINE_STRIP, SurveyMath.segment_points(points[i], points[(i + 1) % points.size], bulges[i]).map { |p| world(p) })
      end

      def draw_areas(view, lots, numbers)
        numbers.each do |id|
          next unless lots[id]
          middle = Builder.roomiest(lots[id]['points'], lots[id]['bulges'], 6)[0]
          view.draw_text(view.screen_coords(world(middle)), Units.area(lots[id]['area']), Tools.text_style('red', 12, true))
        end
      end

      def draw_aim(view)
        return unless @hover
        view.draw_points([world(@hover[:at])], 10, @hover[:corner] ? 2 : 4, lock_color('orange'))
        if @hover[:side] && @first.nil?
          view.draw_text(view.screen_coords(world(@hover[:at])), "   #{Units.length(from_corner(@hover)[0])} from the corner", Tools.text_style('red', 11, true))
        end
        return unless @first && SurveyMath.distance(@first[:at], @hover[:at]) > Slices::SMALL
        draw_lock(view)
        view.line_width = lock_width(4)
        view.drawing_color = lock_color('orange')
        cuts = Slices.crossed(@lots, @first[:at], @hover[:at], @all)
        return view.draw(GL_LINES, [world(@first[:at]), world(@hover[:at])]) if cuts.empty?
        cuts.each { |_, chord| view.draw(GL_LINES, chord.map { |h| world(h[:at]) }) }
        return if cuts.size > 1
        id, chord = cuts[0]
        parts = Slices.divide([@lots[id]['points'], @lots[id]['bulges']], chord).map { |q, w| { 'points' => q, 'bulges' => w, 'area' => SurveyMath.signed_area(q, w) } }
        draw_areas(view, { 0 => parts[0], 1 => parts[1] }, [0, 1])
      end
    end
  end
end
