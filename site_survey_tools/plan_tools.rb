# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # The mouse tools for tables, setbacks, strips and measuring.
  module Tools
    # Runs what a click asks for, and tells what is wrong without losing the tool.
    module Asking
      def attempt(view)
        yield
      rescue ArgumentError => e
        Dialog.tell(e.message)
      ensure
        view.invalidate
      end

      # Ends the tool once this click is over: SketchUp still works with it.
      def finish_with(view)
        view.model.select_tool(nil)
        result = yield
        Dialog.told(result) if result && result['message']
      rescue ArgumentError => e
        Dialog.tell(e.message)
      end
    end

    # Click where the top left corner of the lot table goes.
    class PlaceTable < PointTool
      include Asking

      def initialize(pids, sides)
        super()
        @pids = pids
        @sides = sides
      end

      def tool_name
        'place_table'
      end

      def hint
        'Click where the top left corner of the table goes. Esc to cancel.'
      end

      def clicked(position, view)
        finish_with(view) do
          Builder.operation('Lot Table') do
            group = view.model.entities.add_group
            LotTable.draw(group, @pids, @sides)
            group.transformation = Geom::Transformation.translation(Geom::Vector3d.new(position.x, position.y, position.z + 0.02 * Builder::M))
          end
          { 'message' => 'Lot table placed. It changes along with the lots. Move it like any group, or delete it when you do not need it.' }
        end
      end
    end

    # Click the side of a lot that lies along the road.
    class PickRoadSide < PointTool
      include Asking

      def initialize(plots, sizes)
        super()
        @plots = plots
        @sizes = sizes
        @heights = plots.map { |plot| [plot['pid'], Zones.height(plot['pid'])] }.to_h
      end

      def tool_name
        'road_side'
      end

      def hint
        "Click the side along the road. #{@plots.size > 1 ? "All #{@plots.size} lots take their side on that road as the front." : 'That is the front of the lot.'} Esc to cancel."
      end

      def onMouseMove(_flags, x, y, view)
        mouse = [x.to_f, y.to_f]
        @near = @plots.flat_map { |plot| plot['points'].each_index.map { |i| [plot, i] } }.min_by do |plot, i|
          a, b = ends(plot, i).map { |p| view.screen_coords(p) }.map { |s| [s.x.to_f, s.y.to_f] }
          TopoEdit.to_segment(mouse[0], mouse[1], a, b)
        end
        view.invalidate
      end

      def ends(plot, i)
        points = plot['points']
        [points[i], points[(i + 1) % points.size]].map { |p| Zones.at(p, @heights[plot['pid']]) }
      end

      def onLButtonDown(flags, x, y, view)
        onMouseMove(flags, x, y, view)
        plot, i = @near
        line = plot['points'].values_at(i, (i + 1) % plot['points'].size)
        finish_with(view) { Actions.make_setbacks(@plots, @sizes, line) }
      end

      def draw(view)
        Guide.draw(view)
        return unless @near
        view.line_width = 6
        view.drawing_color = Sketchup::Color.new(28, 126, 214)
        view.draw(GL_LINES, ends(*@near))
      end

      def getExtents
        box = Geom::BoundingBox.new
        @plots.each { |plot| plot['points'].each { |p| box.add(Zones.at(p, @heights[plot['pid']])) } }
        box
      end
    end

    # The middle of a road or easement, in two clicks. work: what is divided, for a road;
    # otherwise plots and the name of the easement.
    class DrawStrip < PointTool
      include Asking

      def initialize(wide, work, plots = nil, name = nil)
        super()
        @wide = wide
        @work = work
        @plots = plots
        @name = name
      end

      def tool_name
        'draw_strip'
      end

      def hint
        what = @work ? 'road' : 'easement'
        return "Click where the middle of the #{what} begins, outside the lots or on their edge. It is #{Units.length(@wide)} wide; type another width to change it. Esc to cancel." unless @first
        "Click where the middle of the #{what} ends. It runs straight through all lots on its way. Esc: pick the first point again."
      end

      def update_status
        super
        Sketchup.vcb_label = "Width (#{Units.name})"
        Sketchup.vcb_value = Units.number(@wide)
      end

      def enableVCB?
        true
      end

      def onUserText(text, view)
        attempt(view) do
          wide = Units.read(text)
          raise ArgumentError, "Not a width: #{text}" unless wide && wide > 0
          @wide = wide
          update_status
        end
      end

      def onMouseMove(_flags, x, y, view)
        @first ? @ip.pick(view, x, y, @from) : @ip.pick(view, x, y)
        view.tooltip = @ip.tooltip
        view.invalidate
      end

      def clicked(position, view)
        unless @first
          @first = position
          @from = Sketchup::InputPoint.new(position)
          return update_status
        end
        return attempt(view) { raise ArgumentError, 'Click a second point, a little further on' } if @first.distance(position).to_f < 0.01 * Builder::M
        from, to = [@first, position]
        finish_with(view) do
          next Actions.make_easement(@plots, survey(from), survey(to), @wide, @name) unless @work
          Actions.make_road(@work, in_plan(from), in_plan(to), @wide)
        end
      end

      def survey(p)
        Builder.to_survey(p)[0, 2]
      end

      def in_plan(p)
        q = p.transform(@work['frame'].inverse)
        [Tools.metres(q.x), Tools.metres(q.y)]
      end

      def onCancel(reason, view)
        return super unless @first && reason != 2
        @first = nil
        update_status
        view.invalidate
      end

      def draw(view)
        super
        return unless @first && @ip.valid?
        a = @first
        b = @ip.position
        long = Math.hypot(b.x.to_f - a.x.to_f, b.y.to_f - a.y.to_f)
        return if long < 0.01
        off = [-(b.y.to_f - a.y.to_f) / long, (b.x.to_f - a.x.to_f) / long].map { |v| v * @wide * Builder::M / 2.0 }
        ring = [[a, 1], [b, 1], [b, -1], [a, -1]].map { |p, k| Geom::Point3d.new(p.x.to_f + off[0] * k, p.y.to_f + off[1] * k, p.z.to_f) }
        view.drawing_color = Sketchup::Color.new(230, 119, 0, 70)
        view.draw(GL_QUADS, ring)
        view.line_width = 3
        view.drawing_color = Sketchup::Color.new(230, 119, 0)
        view.draw(GL_LINE_LOOP, ring)
      end

      def getExtents
        box = super
        box.add(@first) if @first
        box
      end
    end

    # The bearing and the distance between two points.
    class Measure < PointTool
      def tool_name
        'measure'
      end

      def hint
        return 'Click the second point.' if @first && !@done
        "Click the first point#{@done ? ' to measure again' : ', such as a corner'}. Esc to finish."
      end

      def onMouseMove(_flags, x, y, view)
        @first && !@done ? @ip.pick(view, x, y, @from) : @ip.pick(view, x, y)
        view.tooltip = @ip.tooltip
        view.invalidate
      end

      def clicked(position, _view)
        if @first && !@done
          @second = position
          @done = true
          Dialog.measured(told(@first, @second))
        else
          @first = position
          @from = Sketchup::InputPoint.new(position)
          @done = false
        end
        update_status
        Sketchup.status_text = told(@first, @second).tr("\n", '   ') if @done
      end

      # Bearing and distance on the plan, the other way round, and what it rises.
      def told(a, b)
        from = Builder.to_survey(a)
        to = Builder.to_survey(b)
        flat = SurveyMath.distance(from, to)
        return "Straight up or down: #{Units.length((to[2] - from[2]).abs, 3)}" if flat < 0.0005
        way = SurveyMath.azimuth(from, to)
        lines = ["Bearing  #{SurveyMath.format_bearing(way)}", "Distance  #{Units.length(flat, 3)}", "The other way  #{SurveyMath.format_bearing(way + 180.0)}"]
        rise = to[2] - from[2]
        lines << "Rises  #{Units.length(rise, 3)}" if rise.abs >= 0.001
        lines.join("\n")
      end

      def onCancel(reason, view)
        return super unless @first && !@done && reason != 2
        @first = nil
        update_status
        view.invalidate
      end

      def draw(view)
        super
        return unless @first
        to = @done ? @second : (@ip.valid? && @ip.position)
        return unless to
        view.line_width = 3
        view.drawing_color = Sketchup::Color.new(28, 126, 214)
        view.draw(GL_LINES, [@first, to])
        s = view.screen_coords(to)
        view.draw_text(Geom::Point3d.new(s.x + 16, s.y + 12, 0), told(@first, to), text_look)
      end

      def text_look
        Tools.text_style('blue', 12, true)
      end

      def getExtents
        box = super
        [@first, @second].compact.each { |p| box.add(p) }
        box
      end
    end
  end

  module Actions
    module_function

    def measure(_p)
      Sketchup.active_model.select_tool(Tools::Measure.new)
      { 'quiet' => true }
    end
  end
end
