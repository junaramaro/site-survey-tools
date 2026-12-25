# encoding: UTF-8
# frozen_string_literal: true

# Keeps a line in one direction while it is drawn, with the keys of SketchUp's own
# line tool: Right for the red axis, Left for green, Down for along and then square
# to an edge, and Shift to hold the direction there is.
module SiteSurveyTools
  # A direction in plan. Pure Ruby.
  class Lock
    attr_reader :name, :way, :held

    # Pressing the same key again lets go.
    def set(name, way)
      return clear if name == @name && !@held
      put(name, way, false)
    end

    # With Shift: until the key comes up.
    def hold(name, way)
      put(name, way, true) unless @way
    end

    def let_go
      clear if @held
    end

    def clear
      @name = @way = nil
      @held = false
    end

    def put(name, way, held)
      @name = name
      @way = way
      @held = held
    end

    def self.unit(a, b)
      x = b[0] - a[0]
      y = b[1] - a[1]
      length = Math.hypot(x, y)
      length < 1e-9 ? nil : [x / length, y / length]
    end

    # The place on the line through from that is nearest to p.
    def self.onto(from, way, p)
      t = (p[0] - from[0]) * way[0] + (p[1] - from[1]) * way[1]
      [from[0] + way[0] * t, from[1] + way[1] * t]
    end
  end

  module Tools
    # For tools that draw from one place to another. They give lock_start (where the
    # line starts, or nil), lock_plan (model point to plan), lock_world (back) and,
    # if they have any, lock_sides (straight sides that Down can follow).
    module Locking
      NEAR = 7 # pixels from a direction that it snaps to
      COLORS = { 'red' => '#e03131', 'green' => '#2f9e44', 'along' => 'magenta', 'square' => 'magenta', 'held' => 'black' }.freeze
      KEYS_HINT = 'Arrow keys lock the direction: Right red, Left green, Down along or square to an edge. Or hold Shift.'
      SAID = { 'red' => 'the red axis', 'green' => 'the green axis', 'along' => 'parallel to the edge',
               'square' => 'square to the edge', 'held' => 'this direction' }.freeze

      def lock
        @lock ||= Lock.new
      end

      def lock_sides
        []
      end

      # Which direction the line has now, for its colour, or nil.
      def lock_name
        lock.name || (@lock_near && @lock_near[0])
      end

      def lock_color(other)
        COLORS[lock_name] || other
      end

      def lock_width(other)
        lock.way ? other + 2 : other
      end

      # p, or the place in the locked direction. free: p is not a point of something,
      # so it may snap to a direction that is close.
      def steer(view, p, free, edge = nil)
        @lock_edge = edge if edge
        @lock_near = nil
        from = lock_start
        @lock_aim = p
        return p unless from && p
        return Lock.onto(from, lock.way, p) if lock.way
        return p unless free
        best = lock_ways.map { |name, way| [name, way, Lock.onto(from, way, p)] }
                        .map { |n, w, q| [lock_pixels(view, q, p), n, w, q] }.min_by(&:first)
        return p unless best && best[0] < NEAR && lock_pixels(view, from, p) > NEAR * 4
        @lock_near = best[1, 2]
        best[3]
      end

      def lock_pixels(view, a, b)
        s, t = [a, b].map { |q| view.screen_coords(lock_world(q)) }
        Math.hypot(s.x.to_f - t.x.to_f, s.y.to_f - t.y.to_f)
      end

      def lock_axis(index)
        model = Sketchup.active_model
        axis = model.respond_to?(:axes) ? model.axes.axes[index] : [X_AXIS, Y_AXIS][index]
        way = Lock.unit(lock_plan(ORIGIN), lock_plan(ORIGIN.offset(axis, 100.0 * Builder::M)))
        way && way.map { |v| v.abs < 1e-12 ? 0.0 : v }
      end

      def lock_ways
        ways = [['red', lock_axis(0)], ['green', lock_axis(1)]]
        [@lock_edge, lock_sides.last].compact.map { |a, b| Lock.unit(a, b) }.compact.each do |side|
          ways += [['along', side], ['square', [-side[1], side[0]]]]
        end
        ways.select(&:last)
      end

      # Direction of the edge last pointed at, or else of the side drawn last.
      def lock_side
        a, b = @lock_edge || lock_sides.last
        a && Lock.unit(a, b)
      end

      # Ends in plan of the edge the input point is on. Letters have hidden edges.
      def lock_edge_of(point)
        edge = point.valid? && point.respond_to?(:edge) ? point.edge : nil
        return nil unless edge && !edge.hidden?
        ends = [edge.start, edge.end].map { |v| lock_plan(v.position.transform(point.transformation)) }
        SurveyMath.distance(*ends) > 0.01 ? ends : nil
      end

      # From onKeyDown. True if the key was one of these.
      def lock_key(key, repeat, view)
        return false unless [VK_RIGHT, VK_LEFT, VK_DOWN, VK_UP, CONSTRAIN_MODIFIER_KEY].include?(key)
        return true if repeat.to_i > 1
        case key
        when VK_RIGHT then lock_to('red', lock_axis(0))
        when VK_LEFT then lock_to('green', lock_axis(1))
        when VK_DOWN then lock_next_to_edge
        when VK_UP then Sketchup.status_text = 'Heights are typed in the window: this line is drawn in plan.'
        else lock_hold
        end
        lock_again(view)
        true
      end

      def lock_to(name, way)
        way ? lock.set(name, way) : UI.beep
      end

      # Along the edge, then square to it, then free.
      def lock_next_to_edge
        side = lock_side
        return UI.beep unless side
        case lock.name
        when 'along' then lock.put('square', [-side[1], side[0]], false)
        when 'square' then lock.clear
        else lock.put('along', side, false)
        end
      end

      def lock_hold
        from = lock_start
        return unless from && @lock_aim
        name, way = @lock_near || ['held', Lock.unit(from, @lock_aim)]
        lock.hold(name, way) if way
      end

      # From onKeyUp.
      def lock_key_up(key, view)
        return false unless key == CONSTRAIN_MODIFIER_KEY && lock.held
        lock.let_go
        lock_again(view)
        true
      end

      # From onMouseMove. Shift may have come up while another window was in front.
      def lock_seen(flags, x, y)
        lock.let_go if lock.held && !@lock_redo && flags & CONSTRAIN_MODIFIER_MASK == 0
        @lock_mouse = [flags, x, y]
      end

      # Draws the line in its new direction at once, without waiting for the mouse.
      def lock_again(view)
        if @lock_mouse
          @lock_redo = true
          onMouseMove(*@lock_mouse, view)
        end
        Sketchup.status_text = lock.way ? "Locked to #{SAID[lock.name]}. #{lock.held ? 'Let go of Shift' : 'Press the key again'} to release." : KEYS_HINT
        view.invalidate
      ensure
        @lock_redo = false
      end

      # A finished line lets go, as in SketchUp.
      def lock_done
        lock.clear
        @lock_near = @lock_edge = nil
      end

      # The locked direction, through the whole view.
      def draw_lock(view)
        from = lock_start
        return unless from && lock.way
        far = 2000.0
        view.line_width = 1
        view.line_stipple = '-'
        view.drawing_color = COLORS[lock.name]
        view.draw(GL_LINES, [-far, far].map { |t| lock_world([from[0] + lock.way[0] * t, from[1] + lock.way[1] * t]) })
        view.line_stipple = ''
      end
    end

    # The same for tools that work with points in the model instead of a plan.
    module LockingPoints
      include Locking

      def lock_plan(point)
        [Tools.metres(point.x), Tools.metres(point.y)]
      end

      def lock_world(p)
        Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, @lock_z || 0.0)
      end

      # The input point, steered; at its own height.
      def steer_point(view, input)
        at = input.position
        @lock_z = at.z.to_f
        p = steer(view, lock_plan(at), input.degrees_of_freedom >= 2, lock_edge_of(input))
        Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, at.z.to_f)
      end
    end
  end
end
