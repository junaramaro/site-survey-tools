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

    # Draws a lot corner by corner, as with SketchUp's Line tool. Closing it makes the
    # property line. The tool stays for the next one.
    class DrawLot < SketchTool
      SHAPES = { 'line' => 'Straight Sides', 'arc' => 'Arc', 'tangent' => 'Tangent Arc', 'rectangle' => 'Rectangle' }.freeze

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
        n = @sketch.points.size + @sketch.clicks.size
        more = 'Right-click for arcs and rectangles.' if n.zero?
        more ||= 'You can type a bearing too: 40; N 45 E. Arrow keys lock the direction. Backspace takes back a corner. Right-click for arcs.'
        Guide.say("#{step(n)} #{more}")
        Sketchup.vcb_label = @shape == 'rectangle' ? 'Size (m)' : @shape == 'arc' && @sketch.clicks.size == 1 ? 'Radius (m)' : 'Length; bearing'
        Sketchup.vcb_value = ''
      end

      def step(n)
        return 'Click the first corner of the lot.' if n.zero?
        return 'Click the opposite corner, or type the size like 20,15.' if @shape == 'rectangle'
        return 'Click how far the arc bends, or type its radius.' if @shape == 'arc' && @sketch.clicks.size == 1
        n < 3 ? 'Click the next corner, or type a length, such as 40.' : 'Click the next corner, or the first one again to close the lot.'
      end

      # The first corner decides the height: on what was clicked, or at 0.
      def onLButtonDown(flags, x, y, view)
        if @sketch.empty? && @sketch.clicks.empty?
          @ip.pick(view, x, y)
          on = @ip.valid? && @ip.degrees_of_freedom < 3
          self.height = (on ? @ip.position.z : 0.0)
        end
        super
      end

      def add(p)
        super
        finish if @sketch.closed
      end

      def onReturn(view)
        attempt(view) do
          raise ArgumentError, 'A lot needs at least three corners' if @sketch.points.size < 3
          @sketch.close unless @sketch.closed
          finish
        end
      end

      def finish(closed = true)
        unless @sketch.crossings.empty?
          @sketch.undo
          raise ArgumentError, 'The sides of the lot cross each other. The last corner was taken back.'
        end
        line = Actions.draw_line(@sketch.points.map { |p| world(p) }, @sketch.bulges, closed)
        @sketch.clear
        area = line.get_attribute(Builder::DICT, 'area_m2')
        done = area ? format('Lot made: %.2f sq.m.', area) : 'Line made.'
        Guide.say("#{done} Right-click it with the Select tool (Space) to slice it, divide it or label it. Or click to draw another lot.")
      end

      def getMenu(menu)
        self.class::SHAPES.each do |key, title|
          item = menu.add_item(title) { change_shape(key, @sketch.settings) }
          menu.set_validation_proc(item) { @shape == key ? MF_CHECKED : MF_ENABLED }
        end
        menu.add_separator
        view = Sketchup.active_model.active_view
        menu.add_item('Take Back Last Corner') { onKeyDown(8, 1, 0, view) } unless @sketch.points.empty?
        menu.add_item('Close the Lot') { onReturn(view) } if @sketch.points.size > 2
        menu.add_item('Finish as an Open Line') { attempt(view) { finish(false) } } if @sketch.points.size > 1
        menu.add_item('Done') { Sketchup.active_model.select_tool(nil) }
      end
    end

    # Draws what is missing of an open property line, from its last corner on. With
    # 'arc' the two ends are taken already, and only the bend or radius is asked.
    class CompleteLot < DrawLot
      SHAPES = { 'line' => 'Straight Sides', 'arc' => 'Arc', 'tangent' => 'Tangent Arc' }.freeze

      def initialize(line, shape = 'line')
        @line = line
        @bend = shape == 'arc'
        super(shape)
        begin_at_end
      end

      # Works in model coordinates, wherever the line was moved or turned.
      def begin_at_end
        @place = Builder.world_of(@line)
        data = JSON.parse(@line.get_attribute(Builder::DICT, 'boundary'))
        points = data['points'].map { |p| Geom::Point3d.new(*p).transform(@place) }
        self.height = points[0].z
        @sketch.clear
        @sketch.append(points.map { |p| flat(p) }, turned_over(data['bulges'].first(points.size - 1)), false)
        @sketch.steps.clear # what was there cannot be taken back here
        bend
      end

      def turned_over(bulges)
        (@place.xaxis * @place.yaxis) % @place.zaxis < 0 ? bulges.map { |b| -b } : bulges
      end

      def bend
        @sketch.clicks.replace([@sketch.points.first.dup]) if @bend && !@sketch.closed && @sketch.steps.empty? && @sketch.clicks.empty?
        update_status
      end

      def change_shape(shape, settings)
        @bend = false if @sketch && shape != 'arc'
        super
      end

      def tell_tool
        Dialog.tool_changed('complete_lot')
      end

      def step(_n)
        return 'Click how far the curve bends, or type its radius.' if @shape == 'arc' && @sketch.clicks.size == 1
        'Draw the missing side from the last corner: click, or type a length. Click the first corner to close the lot, or press Enter for a straight last side.'
      end

      # The line may be deleted, or changed by Undo, while this waits.
      def attempt(view)
        return view.model.select_tool(nil) unless @line.valid? && !@line.get_attribute(Builder::DICT, 'closed')
        super
        bend if @line.valid?
      end

      def onLButtonDown(flags, x, y, view)
        return view.model.select_tool(nil) unless @line.valid?
        super
      end

      def onKeyDown(key, repeat, flags, view)
        @bend = false if key == 8
        super
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo
        lock_done
        return view.model.select_tool(nil) if @bend || (@sketch.steps.empty? && @sketch.clicks.empty?)
        @sketch.undo until @sketch.steps.empty? && @sketch.clicks.empty?
        tell
        view.invalidate
      end

      def finish(closed = true)
        unless @sketch.crossings.empty?
          @sketch.undo
          raise ArgumentError, 'That side would cross another one. It was taken back.'
        end
        back = @place.inverse
        points = @sketch.points.map { |p| world(p).transform(back).to_a.map(&:to_f) }
        Actions.complete(@line, points, turned_over(@sketch.bulges), closed)
        Sketchup.active_model.select_tool(nil)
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
        what = @area ? "lots of #{SurveyMath.plain(@area)} sq.m" : "#{@count} equal lots"
        if @made
          Guide.say("Divided into #{what}. Type another number to change it, or press Space to go on.")
        elsif @problem
          Guide.say("#{@problem}. Type fewer lots, or point at another side.")
        else
          Guide.say("Point at the side along the road, then click to make #{what}. Type a number for more lots, like 5, " \
                    'or an area for each, like 500 m2. Up and Down change the number. Right turns the lines.')
        end
        Sketchup.vcb_label = 'Lots, or m2 each'
        Sketchup.vcb_value = @area ? "#{SurveyMath.plain(@area)} m2" : @count.to_s
      end

      def values
        a, b = side(@side)
        way = SurveyMath.azimuth(a, b) + (@square ? 90.0 : 0.0)
        { 'mode' => @area ? 'area' : 'equal', 'count' => @area ? '' : @count.to_s, 'area' => @area.to_s, 'direction' => (way % 360.0).to_s }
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
        found = text.match(%r{\A/?\s*([\d.,\s]+?)\s*(x|/|lots?|m2|sq\.?\s*m|sqm|m\u00B2|a)?\z}i)
        number = found && SurveyMath.number(found[1])
        raise ArgumentError, 'Type how many lots, like 5, or the area of each, like 500 m2' unless number && number > 0
        if found[2] =~ /\A(m|s|a)/i
          @area = number.to_f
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
        else return false
        end
        resume(view)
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
