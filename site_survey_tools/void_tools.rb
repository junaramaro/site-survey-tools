# encoding: UTF-8
# frozen_string_literal: true

# Viewport tools for cutting a toposolid.
module SiteSurveyTools
  module Tools
    # Click solids to add them to the voids of a toposolid, or to take them away.
    class PickSolids
      def initialize(group)
        @group = group
        @hover = nil
      end

      def activate
        Dialog.tool_changed('pick_solids')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Guide.say 'Click footings, slabs or other solids to cut with. Click one again to take it away. Esc to finish.'
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def linked
        (Builder.topo_data(@group)['voids'] || []).map { |v| v['pid'] }
      end

      def under(view, x, y)
        helper = view.pick_helper
        helper.do_pick(x, y)
        (0...helper.count).map { |i| helper.path_at(i).first }.find { |e| Voids.candidate?(e) }
      end

      def onMouseMove(_flags, x, y, view)
        @hover = under(view, x, y)
        view.tooltip = @hover ? Voids.name_of(@hover) : ''
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        return view.model.select_tool(nil) unless @group.valid?
        entity = under(view, x, y)
        return UI.beep unless entity
        result = if linked.include?(entity.persistent_id)
                   Actions.change_voids(@group, 'Remove Void') { |rows| rows.reject { |r| r['pid'] == entity.persistent_id } }
                 else
                   Actions.add_voids(@group, [entity])
                 end
        Dialog.cut_changed(result)
      rescue ArgumentError => e
        UI.messagebox(e.message)
      ensure
        view.invalidate
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2 # Undo
      end

      def getExtents
        box = Geom::BoundingBox.new
        box.add(@group.bounds) if @group.valid?
        box
      end

      def draw(view)
        Guide.draw(view)
        return unless @group.valid?
        view.line_width = 3
        found = linked.map { |pid| Voids.find(pid) }.compact
        found.each { |e| outline(view, e, 'blue') }
        outline(view, @hover, 'orange') if @hover && @hover.valid?
      end

      def outline(view, entity, color)
        b = entity.bounds
        view.drawing_color = color
        c = (0..7).map { |i| b.corner(i) }
        view.draw(GL_LINES, [0, 1, 1, 3, 3, 2, 2, 0, 4, 5, 5, 7, 7, 6, 6, 4, 0, 4, 1, 5, 2, 6, 3, 7].map { |i| c[i] })
      end
    end

    # Draws a void: a shape on the ground, then its depth.
    class DrawVoid
      include Locking

      # options: 'shape' (rectangle, polygon, circle), 'sides', 'depth' or
      # 'level' (metres, optional).
      def initialize(group, options)
        @group = group
        @options = options
        @shape = %w[rectangle polygon circle].include?(options['shape']) ? options['shape'] : 'rectangle'
        @ip = Sketchup::InputPoint.new
        restart
      end

      attr_reader :stage, :bottom

      def restart
        @stage = :first # then :second, then :depth
        @a = @b = @ring = nil
        lock_done
      end

      def activate
        Dialog.tool_changed('draw_void', @shape)
        resume(Sketchup.active_model.active_view)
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

      def enableVCB?
        true
      end

      def update_status
        round = @shape != 'rectangle'
        Guide.say({
          first: round ? 'Click the centre.' : 'Click the first corner.',
          second: round ? 'Click for the radius, or type it. Arrow keys or Shift lock the direction.' : 'Click the opposite corner, or type 20,15.',
          depth: 'Move down and click for the depth, or type it. Enter accepts. Type =9.5 for a bottom level.'
        }[@stage])
        Sketchup.vcb_label = { first: '', second: round ? 'Radius (m)' : 'Size (m)', depth: 'Depth (m)' }[@stage]
        Sketchup.vcb_value = @stage == :depth ? format('%.2f', depth) : ''
      end

      # --- shape, in the ground's own metres --------------------------------------

      def local(point)
        p = point.transform(@group.transformation.inverse)
        [Tools.metres(p.x), Tools.metres(p.y), Tools.metres(p.z)]
      end

      def world(p)
        Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, p[2] * Builder::M).transform(@group.transformation)
      end

      def lock_plan(point)
        local(point)[0, 2]
      end

      def lock_world(p)
        world([p[0], p[1], @a ? @a[2] : 0.0])
      end

      # The radius of a round shape. A rectangle always follows the axes.
      def lock_start
        @a[0, 2] if @stage == :second && @shape != 'rectangle'
      end

      def onKeyDown(key, repeat, _flags, view)
        @stage != :depth && @shape != 'rectangle' && lock_key(key, repeat, view)
      end

      def onKeyUp(key, _repeat, _flags, view)
        lock_key_up(key, view)
      end

      # Position under the mouse on the level plane through the first point.
      def on_plane(view, x, y)
        eye, dir = view.pickray(x, y)
        back = @group.transformation.inverse
        a = eye.transform(back)
        b = eye.offset(dir, 1000.0).transform(back)
        drop = b.z.to_f - a.z.to_f
        return nil if drop.abs < 1e-6
        t = (@a[2] * Builder::M - a.z.to_f) / drop
        [Tools.metres(a.x.to_f + (b.x.to_f - a.x.to_f) * t), Tools.metres(a.y.to_f + (b.y.to_f - a.y.to_f) * t), @a[2]]
      end

      def outline
        return nil unless @a && @b
        if @shape == 'rectangle'
          xs = [@a[0], @b[0]].minmax
          ys = [@a[1], @b[1]].minmax
          return nil if xs[1] - xs[0] < 0.01 || ys[1] - ys[0] < 0.01
          return [[xs[0], ys[0]], [xs[1], ys[0]], [xs[1], ys[1]], [xs[0], ys[1]]]
        end
        radius = SurveyMath.distance(@a, @b)
        return nil if radius < 0.01
        n = @shape == 'circle' ? 24 : @options['sides']
        start = Math.atan2(@b[1] - @a[1], @b[0] - @a[0])
        (0...n).map do |i|
          turn = start + 2.0 * Math::PI * i / n
          [@a[0] + radius * Math.cos(turn), @a[1] + radius * Math.sin(turn)]
        end
      end

      def close_shape
        @ring = outline || raise(ArgumentError, 'That shape is too small')
        data = Builder.topo_data(@group)
        rim = TopoEdit.rim_loop(data['triangles']).map { |i| data['points'][i] }
        unless @ring.any? { |p| Tin.inside?(p, rim) } || rim.any? { |p| Tin.inside?(p, @ring) }
          raise ArgumentError, 'Draw the void on the toposolid'
        end
        @top = Voids.highest(data, @ring)
        # Depth counts from the ground in the middle, as the list shows it.
        middle = Builder.centroid(@ring)
        @surface = Tin.elevation_at(middle[0], middle[1], data['points'], data['triangles'])
        @bottom = @options['level'] ? level_to_local(@options['level']) : @surface - (@options['depth'] || 1.0)
        @stage = :depth
      end

      def level_to_local(level)
        o = ORIGIN.transform(@group.transformation)
        level - Builder.elevation_of(o.z)
      end

      def depth
        @surface - @bottom
      end

      def finish(view)
        raise ArgumentError, 'The bottom of the void must be below the ground' if @top - @bottom < 0.01
        data = Builder.topo_data(@group)
        entity = nil
        result = Actions.change_voids(@group, 'Draw Void') do |rows|
          entity = Voids.box(@group, @ring, @bottom, @top, "Void #{(data['voids'] || []).size + 1}")
          Voids.mark(entity)
          rows << Voids::DEFAULTS.merge('role' => 'removed', 'open' => true, 'pid' => entity.persistent_id, 'name' => entity.name)
        end
        restart
        update_status
        Dialog.cut_changed(result)
        view.invalidate
      end

      # --- events ------------------------------------------------------------------

      def attempt(view)
        return view.model.select_tool(nil) unless @group.valid?
        yield
      rescue ArgumentError => e
        UI.messagebox(e.message)
      ensure
        update_status if @group.valid?
        view.invalidate
      end

      def onMouseMove(flags, x, y, view)
        lock_seen(flags, x, y)
        case @stage
        when :first
          @ip.pick(view, x, y)
          view.tooltip = @ip.tooltip
        when :second
          @ip.pick(view, x, y)
          # Follow snapping to real geometry; otherwise stay level with the start.
          snapped = @ip.valid? && @ip.degrees_of_freedom < 2
          p = snapped ? local(@ip.position) : on_plane(view, x, y)
          p = steer(view, p[0, 2], !snapped, lock_edge_of(@ip)) if p
          @b = [p[0], p[1], @a[2]] if p
        else
          start = world([@ring[0][0], @ring[0][1], @surface])
          on_line, = Geom.closest_points([start, Z_AXIS], view.pickray(x, y))
          moved = on_line ? Tools.metres(start.z.to_f - on_line.z.to_f) : 0.0
          # The preset depth stays until the mouse is clearly below the surface.
          @bottom = @surface - (moved * 20).round / 20.0 if moved > 0.04
          Sketchup.vcb_value = format('%.2f', depth)
        end
        view.invalidate
      end

      def onLButtonDown(flags, x, y, view)
        attempt(view) do
          case @stage
          when :first
            @ip.pick(view, x, y)
            @a = local(@ip.position)
            @stage = :second
          when :second
            onMouseMove(flags, x, y, view)
            close_shape
            lock_done
          else
            finish(view)
          end
        end
      end

      def onReturn(view)
        attempt(view) { finish(view) } if @stage == :depth
      end

      def onUserText(text, view)
        attempt(view) do
          s = text.to_s.strip
          case @stage
          when :second then type_size(s)
          when :depth
            value = SurveyMath.number(s.sub(/\A=/, ''))
            raise ArgumentError, "Not a number: #{text}" unless value
            @bottom = s.start_with?('=') ? level_to_local(value) : @surface - value
            finish(view)
          else raise ArgumentError, 'Click a point first'
          end
        end
      end

      def type_size(text)
        toward = @b || [@a[0] + 1, @a[1] + 1]
        if @shape == 'rectangle'
          sizes = text.split(/\s*[;x]\s*|,\s*/i).map { |t| SurveyMath.number(t) }
          raise ArgumentError, 'Type the size like 20,15' unless sizes.size == 2 && sizes.all? { |v| v && v > 0 }
          @b = [@a[0] + sizes[0] * (toward[0] < @a[0] ? -1 : 1), @a[1] + sizes[1] * (toward[1] < @a[1] ? -1 : 1), @a[2]]
        else
          radius = SurveyMath.number(text)
          raise ArgumentError, "Not a radius: #{text}" unless radius && radius > 0
          far = [SurveyMath.distance(@a, toward), 1e-9].max
          @b = [@a[0] + (toward[0] - @a[0]) / far * radius, @a[1] + (toward[1] - @a[1]) / far * radius, @a[2]]
        end
        close_shape
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo
        return view.model.select_tool(nil) if @stage == :first
        restart
        update_status
        view.invalidate
      end

      # --- drawing -----------------------------------------------------------------

      def getExtents
        box = Geom::BoundingBox.new
        return box unless @group.valid?
        box.add(@group.bounds)
        box.add(world([@ring[0][0], @ring[0][1], @bottom])) if @stage == :depth
        box
      end

      def draw(view)
        Guide.draw(view)
        @ip.draw(view) if @stage != :depth && @ip.valid?
        return unless @a
        ring = @ring || outline
        return unless ring
        view.line_width = 3
        view.drawing_color = 'orange'
        heights = @stage == :depth ? [@top, @bottom] : [@a[2]]
        loops = heights.map { |z| ring.map { |p| world([p[0], p[1], z]) } }
        loops.each { |l| view.draw(GL_LINE_STRIP, l + [l[0]]) }
        if loops.size == 2
          view.draw(GL_LINES, loops[0].zip(loops[1]).flatten) if ring.size <= 12
          note = format('  %.2f m deep, bottom at %.2f', depth, Builder.elevation_of(loops[1][0].z))
          view.draw_text(view.screen_coords(loops[1][0]), note, Tools.text_style('red', 12, true))
        end
      end
    end
  end
end
