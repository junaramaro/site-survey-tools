# encoding: UTF-8
# frozen_string_literal: true

# Tools to work with in the drawing itself, without the window.
module SiteSurveyTools
  module Tools
    # A click on another property line or subdivision while lines are edited goes on
    # with that one. nil if there is none.
    def self.edit_other(view, x, y, now)
      found = Choose.new(%w[line lots], 'to edit').under(view, x, y)
      return nil if found.nil? || found[0] == now
      Actions.select_only([found[0]])
      Quick.edit_lines
      true
    end

    # A command was chosen before anything was selected: click what it is for.
    class Choose
      EDGES = [[0, 1], [1, 3], [3, 2], [2, 0], [4, 5], [5, 7], [7, 6], [6, 4], [0, 4], [1, 5], [2, 6], [3, 7]].freeze
      NAMES = { 'line' => 'a property line', 'lots' => 'lots', 'ground' => 'ground', 'face' => 'a flat face' }.freeze

      # kinds: see Quick.kind. what: what for, as in "to slice".
      def initialize(kinds, what, &done)
        @kinds = kinds
        @what = what
        @done = done
      end

      def names
        found = @kinds.map { |k| NAMES[k] }
        found.size > 1 ? "#{found[0..-2].join(', ')} or #{found.last}" : found[0]
      end

      def activate
        Dialog.tool_changed('choose')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Guide.say("Click #{names} #{@what}. What you can click lights up. Esc to cancel.")
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      # [what to select, where it is] under the mouse, or nil.
      def under(view, x, y)
        helper = view.pick_helper
        helper.do_pick(x, y, PICK_PIXELS)
        (0...helper.count).each do |i|
          path = helper.path_at(i)
          at = path.index { |e| @kinds.include?(Quick.kind_of(e)) }
          next unless at && (at.zero? || !path[at].is_a?(Sketchup::Face)) && path[0...at].all? { |e| Quick.kind_of(e) }
          frame = path[0...at].map(&:transformation).inject(Geom::Transformation.new) { |a, b| a * b }
          return [path[at], frame]
        end
        nil
      end

      def onMouseMove(_flags, x, y, view)
        @hover = under(view, x, y)
        entity = @hover && @hover[0]
        view.tooltip = entity.respond_to?(:name) ? entity.name.to_s : ''
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        found = under(view, x, y)
        unless found
          UI.beep
          Guide.say("That is not #{names}. Click one that lights up when the mouse is on it. Esc to cancel.")
          return view.invalidate
        end
        Actions.select_only([found[0]])
        view.model.select_tool(nil)
        @done.call
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2
      end

      def getExtents
        Geom::BoundingBox.new
      end

      def draw(view)
        Guide.draw(view)
        entity, frame = @hover
        return unless entity && entity.valid?
        view.line_width = 3
        view.drawing_color = 'orange'
        if entity.is_a?(Sketchup::Face)
          points = entity.outer_loop.vertices.map { |v| v.position.transform(frame) }
          return view.draw(GL_LINE_LOOP, points)
        end
        box = entity.bounds
        corner = (0..7).map { |i| box.corner(i).transform(frame) }
        view.draw(GL_LINES, EDGES.flat_map { |a, b| [corner[a], corner[b]] })
      end
    end

    # Draws a lot corner by corner, as with SketchUp's Line tool. Started on the open end
    # of a property line it goes on from there, and clicking the open end of another one
    # joins them. Closing it makes the lot. The tool stays for the next one.
    class DrawLot < SketchTool
      SHAPES = { 'line' => 'Straight Sides (Tab)', 'arc' => 'Curve (Tab)', 'tangent' => 'Smooth Curve', 'rectangle' => 'Rectangle' }.freeze
      TAB = 9
      SAME = 0.002 # metres

      attr_reader :line

      def initialize(shape = 'line')
        super('lot', shape, Actions.sketch_settings({}))
      end

      def activate
        tell_tool
        resume(Sketchup.active_model.active_view)
      end

      def tell_tool
        Dialog.tool_changed('draw_lot')
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def tell
        update_status
      end

      def update_status
        return unless @sketch # while it is being made
        Guide.say("#{step(@sketch.points.size + @sketch.clicks.size)} #{keys}")
        Sketchup.vcb_label = @shape == 'rectangle' ? "Size (#{Units.name})" : bending? ? "Radius (#{Units.name})" : 'Length; bearing'
        Sketchup.vcb_value = ''
      end

      def step(n)
        return @left ? 'Line left open. Press Enter again to close it with a straight side.' : first_step if n.zero?
        return 'Click the opposite corner, or type the size like 20,15.' if @shape == 'rectangle'
        return 'Click how far the curve bends, or type its radius.' if bending?
        what = @shape == 'line' ? 'corner' : 'end of the curve'
        return "Click the next #{what}, or type a length, such as 40." if n < 3
        ends.empty? ? "Click the next #{what}, or the first corner to close the lot." : "Click the next #{what}, or an orange dot to connect."
      end

      def first_step
        ends.empty? ? 'Click the first corner of the lot.' : 'Click the first corner, or an orange dot to go on from that line.'
      end

      def keys
        tab = @shape == 'line' ? 'Tab: curve.' : 'Tab: straight.'
        return "#{tab} Right-click for a rectangle." if @sketch.empty? && @sketch.clicks.empty?
        "#{tab} #{'Enter: stop here and leave it open. ' if @sketch.steps.any?}Backspace: take back. You can type a bearing too: 40; N 45 E."
      end

      # The two ends of the curve are clicked, and its bend is next.
      def bending?
        @shape == 'arc' && @sketch.needed - @sketch.clicks.size == 1 && (@sketch.points.size + @sketch.clicks.size) > 1
      end

      # The place that was clicked first stays when the shape changes.
      def change_shape(shape, settings)
        start = @sketch.clicks.first if @sketch && @sketch.points.empty? && shape != 'rectangle'
        super
        @sketch.clicks << start if start && shape != 'tangent'
        update_status
      end

      # --- open ends of lines that are there

      # [{ line:, at: place in the model, flat: place in plan }, ...]. Kept for a moment,
      # as this is asked with every move of the mouse.
      def ends
        now = Time.now.to_f
        return @ends if @ends && now - @ends_at < 1.0 && @ends.all? { |e| e[:line].valid? }
        @ends_at = now
        list = Sketchup.active_model.active_entities
        lines = list.size > Quick::CROWD ? [] : list.grep(Sketchup::Group).select { |g| Actions.open_line?(g) && g != @line && Quick.seen?(g) && !g.locked? }
        @ends = lines.first(200).flat_map { |g| shape_in_model(g)[0].values_at(0, -1).map { |p| { line: g, at: p, flat: flat(p) } } }
      end

      def look_again
        @ends = nil
      end

      # Its corners as they are in the model, and its curves as seen from above.
      def shape_in_model(line)
        place = Builder.world_of(line)
        data = JSON.parse(line.get_attribute(Builder::DICT, 'boundary'))
        points = data['points'].map { |p| Geom::Point3d.new(*p).transform(place) }
        [points, turned_over(place, data['bulges'].first(points.size - 1))]
      end

      def turned_over(place, bulges)
        (place.xaxis * place.yaxis) % place.zaxis < 0 ? bulges.map { |b| -b } : bulges
      end

      def end_near(view, x, y)
        near = ends.map { |e| [e, screen_gap(view, e[:at], x, y)] }.min_by(&:last)
        near[0] if near && near[1] < PICK_PIXELS
      end

      def screen_gap(view, point, x, y)
        s = view.screen_coords(point)
        Math.hypot(s.x.to_f - x, s.y.to_f - y)
      end

      # The end of a line at a place in plan. Of lines one above the other, the one at
      # this height.
      def end_at(p)
        ends.select { |e| SurveyMath.distance(e[:flat], p) < SAME }.min_by { |e| (e[:at].z.to_f - (@height || 0.0)).abs }
      end

      def place(view, x, y)
        @over = lock.way || bending? || @shape == 'rectangle' ? nil : end_near(view, x, y)
        first = @over && closing(view) { |u, v| Math.hypot(u - x, v - y) }
        @over = nil if first
        @over ? @over[:flat].dup : super
      end

      def onMouseMove(flags, x, y, view)
        forget if stale?
        super
        return unless @over
        view.tooltip = (@sketch.empty? && @sketch.clicks.empty? ? 'Go on from this line' : 'Connect to this line')
      end

      # Goes on from one end of a line that is there.
      def go_on(line, from)
        points, bulges = shape_in_model(line)
        flats = points.map { |p| flat(p) }
        flats, bulges = Builder.reversed(flats, bulges, false) if SurveyMath.distance(flats.first, from) < SurveyMath.distance(flats.last, from)
        @sketch.clear
        @sketch.append(flats, bulges, false)
        @sketch.steps.clear # what was there cannot be taken back here
        self.height = points[0].z
        @line = line
        @known = line.get_attribute(Builder::DICT, 'boundary')
        look_again
        tell
      end

      # The line may be deleted, or changed by Undo, while this waits.
      def stale?
        @line && !(@line.valid? && Actions.open_line?(@line) && @line.get_attribute(Builder::DICT, 'boundary') == @known)
      end

      def forget
        @line = @known = @left = nil
        @sketch.clear
        look_again
        tell
      end

      # --- clicks and keys

      def attempt(view)
        return forget if stale?
        super
      end

      # The first corner decides the height: on what was clicked, or at 0.
      def onLButtonDown(flags, x, y, view)
        forget if stale?
        look_again
        if @sketch.empty? && @sketch.clicks.empty?
          @left = nil
          from = @shape != 'rectangle' && end_near(view, x, y)
          if from
            go_on(from[:line], from[:flat])
            return view.invalidate
          end
          @ip.pick(view, x, y)
          on = @ip.valid? && @ip.degrees_of_freedom < 3
          self.height = (on ? @ip.position.z : 0.0)
        end
        super
      end

      def add(p)
        last = @sketch.clicks.last || @sketch.points.last
        return if last && !bending? && SurveyMath.distance(last, p) < 1e-4 # clicked twice
        if @shape == 'line' && @sketch.points.size == 2 && SurveyMath.distance(@sketch.points[0], p) < SAME
          raise ArgumentError, 'One side cannot close a lot. Click another corner first, or press Tab for a curve.'
        end
        super
        return finish if @sketch.closed
        found = @sketch.clicks.empty? && @sketch.steps.any? && end_at(@sketch.points.last)
        connect(found[:line]) if found
      end

      # What was drawn ends on another open line: that becomes part of it.
      def connect(other)
        points, bulges = shape_in_model(other)
        @sketch.append(points.map { |p| flat(p) }, bulges, false)
        unless @sketch.crossings.empty?
          2.times { @sketch.undo }
          raise ArgumentError, 'The sides would cross each other. The last one was taken back.'
        end
        far = @sketch.points.last.dup
        moved = (shape_in_model(other)[0][0].z.to_f - (@height || 0.0)).abs > 0.01 * Builder::M
        closed = @sketch.closed
        kept = finish(closed, other)
        return if closed || !kept
        go_on(kept, far)
        Guide.say("Connected. Click the last orange dot to close the lot, or press Enter to leave it open. #{'The lines were at different heights: they are at the same one now. ' if moved}#{keys}")
      end

      def onReturn(view)
        attempt(view) do
          if @sketch.steps.empty?
            next close_left if @left && @sketch.clicks.empty? && @sketch.empty?
            next leave_it if @line
            raise ArgumentError, 'Draw at least one side first'
          end
          @sketch.clicks.clear
          finish(false)
        end
      end

      # Nothing new was drawn: the line stays as it is.
      def leave_it
        line = @line
        forget
        @left = line
        tell
      end

      # Enter for the second time.
      def close_left
        line = @left
        @left = nil
        return tell unless line.valid? && Actions.open_line?(line)
        Actions.select_only([line])
        told = Actions.close_line({})['message']
        look_again
        tell
        Dialog.tell(told)
      end

      # A straight side back to the beginning.
      def close_now(view)
        attempt(view) do
          @sketch.clicks.clear
          @sketch.close
          finish
        end
      end

      def onKeyDown(key, repeat, flags, view)
        if key == TAB
          change_shape(@shape == 'line' ? 'arc' : 'line', @sketch.settings) if repeat.to_i < 2
          view.invalidate
          return true
        end
        if key == 8 && @line && @sketch.steps.empty? && @sketch.clicks.empty?
          forget
          view.invalidate
          return true
        end
        super
      end

      def onCancel(reason, view)
        if reason == 2 # Undo
          look_again
          forget if stale?
          return
        end
        return super if @sketch.empty? && @sketch.clicks.empty?
        lock_done
        forget
        view.invalidate
      end

      # other: a line that what was drawn ends on. The line it started from stays, or else
      # that one. Returns the property line.
      def finish(closed = true, other = nil)
        unless @sketch.crossings.empty?
          @sketch.undo
          raise ArgumentError, 'The sides of the lot cross each other. The last corner was taken back.'
        end
        if closed && SurveyMath.signed_area(@sketch.points, @sketch.bulges).abs < 0.01
          @sketch.undo
          raise ArgumentError, 'These corners enclose nothing. The last one was taken back.'
        end
        stays = @line || other
        made = stays ? extend_line(stays, closed, other) : Actions.draw_line(@sketch.points.map { |p| world(p) }, @sketch.bulges, closed)
        @line = nil
        @sketch.clear
        @left = closed ? nil : made
        look_again
        tell
        Guide.say("#{done(made)} Right-click it with the Select tool (Space) to slice it, divide it or label it. Or click to draw another lot.") if closed
        made
      end

      def done(line)
        area = line.get_attribute(Builder::DICT, 'area_m2')
        area ? "Lot made: #{Units.area(area)}." : 'Line made.'
      end

      # Corner 1 and the direction of the line that stays, stay.
      def extend_line(line, closed, other)
        first, second = shape_in_model(line)[0].first(2).map { |p| flat(p) }
        points, bulges = in_order(@sketch.points, @sketch.bulges, closed, first, second)
        place = Builder.world_of(line)
        back = place.inverse
        level = shape_in_model(line)[0][0].z
        local = points.map { |p| Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, level).transform(back).to_a.map(&:to_f) }
        Actions.complete(line, local, turned_over(place, bulges), closed, other == line ? nil : other)
        line
      end

      def in_order(points, bulges, closed, first, second)
        at = ->(p) { points.each_index.min_by { |i| SurveyMath.distance(points[i], p) } }
        n = points.size
        a = at.call(first)
        b = at.call(second)
        if closed ? (a - b) % n == 1 && n > 2 : b < a
          points, bulges = Builder.reversed(points, bulges, closed)
          a = at.call(first)
        end
        closed ? [points.rotate(a), bulges.first(n).rotate(a)] : [points, bulges]
      end

      def getMenu(menu)
        self.class::SHAPES.each do |key, title|
          item = menu.add_item(title) { change_shape(key, @sketch.settings) }
          menu.set_validation_proc(item) { @shape == key ? MF_CHECKED : MF_ENABLED }
        end
        menu.add_separator
        view = Sketchup.active_model.active_view
        if @sketch.steps.any?
          menu.add_item('Take Back Last Corner') { onKeyDown(8, 1, 0, view) }
          menu.add_item('Stop Here, Leave It Open (Enter)') { onReturn(view) }
        end
        menu.add_item('Close with a Straight Side') { close_now(view) } if @sketch.points.size > 2
        menu.add_item('Done') { Sketchup.active_model.select_tool(nil) }
      end

      def getExtents
        box = super
        ends.each { |e| box.add(e[:at]) }
        box
      end

      def draw(view)
        super
        return if @shape == 'rectangle'
        dots = ends.map { |e| e[:at] }
        dots << world(@sketch.points.first) if @line && !@sketch.closed && @sketch.points.size > (@shape == 'line' ? 2 : 1)
        view.draw_points(dots, 9, 2, 'orange') unless dots.empty?
        view.draw_points([@over[:at]], 16, 1, 'orange') if @over
      end
    end

    # Draws what is missing of one open property line, from its last corner on. With
    # 'arc' the two ends are taken already, and only the bend or radius is asked.
    class CompleteLot < DrawLot
      SHAPES = { 'line' => 'Straight Sides (Tab)', 'arc' => 'Curve (Tab)', 'tangent' => 'Smooth Curve' }.freeze

      def initialize(line, shape = 'line')
        @bend = shape == 'arc'
        super(shape)
        go_on(line, flat(shape_in_model(line)[0].last))
        bend
      end

      def bend
        @sketch.clicks.replace([@sketch.points.first.dup]) if @bend && !@sketch.closed && @sketch.steps.empty? && @sketch.clicks.empty?
        update_status
      end

      def change_shape(shape, settings)
        @bend = false if @line # not while it is being made
        super
      end

      def tell_tool
        Dialog.tool_changed('complete_lot')
      end

      def step(_n)
        return 'Click how far the curve bends, or type its radius.' if bending?
        'Draw the missing side: click an orange dot, or anywhere for a new corner.'
      end

      # One line is all it is for.
      def forget
        @line = nil
        Sketchup.active_model.select_tool(nil)
      end

      def attempt(view)
        super
        bend if @line && @line.valid?
      end

      def onLButtonDown(flags, x, y, view)
        return forget if @line.nil? || stale?
        super
      end

      def onKeyDown(key, repeat, flags, view)
        if key == 8 && @sketch.steps.empty? && (@bend || @sketch.clicks.empty?) # the line itself stays
          @bend = false
          @sketch.clicks.clear
          tell
          return true
        end
        super
      end

      def onCancel(reason, view)
        return super if reason == 2
        lock_done
        return forget if @bend || (@sketch.steps.empty? && @sketch.clicks.empty?)
        @sketch.undo until @sketch.steps.empty? && @sketch.clicks.empty?
        tell
        view.invalidate
      end

      def finish(closed = true, other = nil)
        made = super
        return made if other && !closed # its last side is still missing
        Sketchup.active_model.select_tool(nil)
        made
      end
    end

    # Divides a parcel into equal lots, or lots of one area. Point at the road side,
    # type how many, click. Type another number afterwards to change it, as with an
    # array of copies in SketchUp.
    class DivideLot
      attr_reader :count, :area, :square

      def initialize
        @count = 2
        @area = nil
        @square = true # lines run square to the side pointed at
        @side = 0
        read
      end

      def read
        work = Actions.slicing
        @entity = work['entity'] || Builder.chosen.first
        @frame = work['frame']
        @plan = work['plan']
        @key = nil
      end

      def activate
        Dialog.tool_changed('divide')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        preview
        status
        view.invalidate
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

      def status
        what = @area ? "lots of #{Units.area(@area)}" : "#{@count} equal lots"
        if @made
          Guide.say("Divided into #{what}. Type another number to change it, or press Space to go on.")
        elsif @problem
          Guide.say("#{@problem}. Type fewer lots, or point at another side.")
        else
          Guide.say("Point at the side along the road, then click to make #{what}. Type a number for more lots, like 5, " \
                    "or an area for each, like #{Units.feet? ? '5000 sqft' : '500 m2'}. " \
                    ' Up and Down change the number. Right turns the lines. Tab: slice by hand instead.')
        end
        Sketchup.vcb_label = "Lots, or #{Units.area_name} each"
        Sketchup.vcb_value = @area ? Units.area(@area) : @count.to_s
      end

      def values
        a, b = side(@side)
        way = SurveyMath.azimuth(a, b) + (@square ? 90.0 : 0.0)
        { 'mode' => @area ? 'area' : 'equal', 'count' => @area ? '' : @count.to_s, 'area' => @area.to_s, 'metric' => true, 'direction' => (way % 360.0).to_s }
      end

      def side(i)
        points = @plan['points']
        [points[i], points[(i + 1) % points.size]]
      end

      # The lots as they would be, worked out only when something changed.
      def preview
        now = [@count, @area, @square, @side]
        return if @made || @key == now
        @key = now
        @problem = @shown = nil
        work, plan = Actions.auto_plan(values)
        @shown = PreviewLots.new(plan, work['frame'])
      rescue ArgumentError => e
        @problem = e.message.sub(/\.\z/, '')
      end

      def onMouseMove(_flags, x, y, view)
        return if @made
        near = nearest(view, x, y)
        return if near.nil? || near == @side
        @side = near
        resume(view)
      end

      # The side closest to the mouse on the screen.
      def nearest(view, x, y)
        mouse = [x.to_f, y.to_f]
        (0...@plan['points'].size).min_by do |i|
          a, b = side(i).map { |p| view.screen_coords(world(p)) }.map { |s| [s.x.to_f, s.y.to_f] }
          apart(mouse, a, b)
        end
      end

      # From a point to a line between two others.
      def apart(p, a, b)
        way = [b[0] - a[0], b[1] - a[1]]
        long = way[0]**2 + way[1]**2
        t = long.zero? ? 0.0 : ((p[0] - a[0]) * way[0] + (p[1] - a[1]) * way[1]) / long
        t = [[t, 0.0].max, 1.0].min
        SurveyMath.distance(p, [a[0] + way[0] * t, a[1] + way[1] * t])
      end

      def world(p)
        Builder.plan_point(@plan, p).transform(@frame)
      end

      def attempt(view)
        yield
      rescue ArgumentError => e
        Dialog.tell(e.message)
      ensure
        view.invalidate
      end

      def onLButtonDown(_flags, _x, _y, view)
        return view.model.select_tool(nil) if @made
        attempt(view) { make }
      end

      def onReturn(view)
        onLButtonDown(0, 0, 0, view)
      end

      def make
        work, plan = Actions.auto_plan(values)
        names = Slices.numbers(plan).map { |id| [id, "Lot #{id}"] }.to_h
        Actions.save_plan(work, plan, 'Divide', names)
        @made = true
        status
      end

      def onUserText(text, view)
        attempt(view) do
          read_number(text.to_s.strip)
          again if @made
          resume(view)
        end
      end

      # 5, 5x and /5 are lots; 500 m2, 500 sqm and 500a are areas.
      def read_number(text)
        found = text.match(%r{\A/?\s*([\d.,\s]+?)\s*(x|/|lots?|m2|sq\.?\s*m|sqm|m\u00B2|sq\.?\s*ft|sqft|ft2|a)?\z}i)
        number = found && SurveyMath.number(found[1])
        raise ArgumentError, 'Type how many lots, like 5, or the area of each, like 500 m2' unless number && number > 0
        if found[2] =~ /\A(m|s|a|f)/i
          @area = found[2] =~ /\Aa/i ? number * Units.factor**2 : Units.read_area(text)
        else
          raise ArgumentError, 'Type a whole number of lots, from 2 to 500' unless number == number.to_i && number.between?(2, 500)
          @count = number.to_i
          @area = nil
        end
      end

      # Another number for what was just made: back one step, and divide anew.
      def again
        Sketchup.undo
        raise ArgumentError, 'The parcel is gone. Select it and divide again.' unless @entity && @entity.valid?
        Actions.select_only([@entity])
        @made = false
        read
        make
      end

      def onKeyDown(key, _repeat, _flags, view)
        return false if @made
        case key
        when VK_UP then more(1)
        when VK_DOWN then more(-1)
        when VK_RIGHT, VK_LEFT then @square = !@square
        when 9 then return slice_instead # Tab
        else return false
        end
        resume(view)
        true
      end

      # Lines wherever the user wants them, instead of equal lots.
      def slice_instead
        UI.start_timer(0, false) { Quick.run('slice_start', 'mode' => 'slice') }
        true
      end

      def more(by)
        @area = nil
        @count = [[@count + by, 2].max, 500].min
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2
      end

      def getMenu(menu)
        [2, 3, 4, 5, 6, 8, 10].each { |n| menu.add_item("#{n} Lots") { onUserText(n.to_s, Sketchup.active_model.active_view) } }
        menu.add_separator
        menu.add_item('Slice by Hand Instead') { slice_instead } unless @made
        menu.add_item('Turn the Lines') { onKeyDown(VK_RIGHT, 1, 0, Sketchup.active_model.active_view) } unless @made
        menu.add_item('Done') { Sketchup.active_model.select_tool(nil) }
      end

      def getExtents
        box = Geom::BoundingBox.new
        @plan['points'].each { |p| box.add(world(p)) }
        box
      end

      def draw(view)
        Guide.draw(view)
        return if @made
        @shown.draw_lots(view) if @shown
        view.line_width = 6
        view.drawing_color = @problem ? 'red' : Sketchup::Color.new(28, 126, 214)
        view.draw(GL_LINES, side(@side).map { |p| world(p) })
      end
    end
  end
end
