# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  module Tools
    # Drags the bearings, names and corner numbers of property lines and lots. A click
    # puts a bearing on the other side of its line, Delete puts a text back.
    class MoveTexts
      GRIP = 12 # pixels

      attr_reader :texts, :chosen

      def initialize(lines)
        @lines = lines
        read
      end

      # [{ line:, place: (to the model), z:, key:, parts: see Texts::List }]
      def read
        @seen = signs
        @texts = @lines.select(&:valid?).flat_map { |line| texts_of(line) }
        @hover = @drag = nil
        @chosen = nil unless @chosen && find(@chosen)
        @frames = nil
      end

      def texts_of(line)
        place = Builder.world_of(line)
        z = JSON.parse(line.get_attribute(Builder::DICT, 'boundary'))['points'][0][2] + 0.02 * Builder::M
        Texts.places(line).map { |parts| { line: line, place: place, back: place.inverse, z: z, key: parts[0][:of][:key], of: parts[0][:of], parts: parts } }
      end

      # What the lines looked like, to notice Undo.
      def signs
        @lines.map { |l| l.valid? ? [l.get_attribute(Builder::DICT, 'texts'), l.get_attribute(Builder::DICT, 'boundary'), l.transformation.to_a] : nil }
      end

      def find(id)
        @texts.find { |t| [t[:line], t[:key]] == id }
      end

      def activate
        Dialog.tool_changed('move_texts')
        resume(Sketchup.active_model.active_view)
      end

      def resume(view)
        Guide.say 'Drag a text to move it. Click a bearing to put it on the other side of its line. Delete puts back what you clicked. Esc to finish.'
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def deactivate(view)
        Dialog.tool_changed(nil)
        view.invalidate
      end

      # --- places

      def world(text, p)
        Geom::Point3d.new(p[0] * Builder::M, p[1] * Builder::M, text[:z]).transform(text[:place])
      end

      # Middle of all its lines, in metres within the group.
      def middle(text)
        sum = text[:parts].map { |t| t[:at] }.inject([0.0, 0.0]) { |s, p| [s[0] + p[0], s[1] + p[1]] }
        sum.map { |v| v / text[:parts].size }
      end

      # Corners of the box around each line of a text, moved by d.
      def boxes(text, d = [0.0, 0.0])
        text[:parts].map do |t|
          a = t[:angle] * Math::PI / 180.0
          x = [Math.cos(a) * t[:wide] / 2.0, Math.sin(a) * t[:wide] / 2.0]
          y = [-Math.sin(a) * t[:high] * 0.7, Math.cos(a) * t[:high] * 0.7]
          [[-1, -1], [1, -1], [1, 1], [-1, 1]].map { |i, j| [t[:at][0] + d[0] + x[0] * i + y[0] * j, t[:at][1] + d[1] + x[1] * i + y[1] * j] }
        end
      end

      def on_plane(view, x, y, text)
        eye, dir = view.pickray(x, y)
        a = eye.transform(text[:back])
        b = eye.offset(dir, 1000.0).transform(text[:back])
        drop = b.z.to_f - a.z.to_f
        return nil if drop.abs < 1e-6
        t = (text[:z] - a.z.to_f) / drop
        [Tools.metres(a.x.to_f + (b.x.to_f - a.x.to_f) * t), Tools.metres(a.y.to_f + (b.y.to_f - a.y.to_f) * t)]
      end

      # The text under the mouse: on its grip, or else anywhere on it.
      def under(view, x, y)
        near = @texts.map { |t| [(s = view.screen_coords(world(t, middle(t)))) && Math.hypot(s.x - x, s.y - y), t] }.min_by(&:first)
        return nil unless near
        return near[1] if near[0] < GRIP
        last = nil
        at = nil
        @texts.find do |t|
          at = on_plane(view, x, y, t) unless last.equal?(t[:line])
          last = t[:line]
          at && boxes(t).any? { |box| Tin.inside?(at, box) }
        end
      end

      # --- events

      def ready?(view)
        return true if signs == @seen
        read
        return true unless @texts.empty?
        view.model.select_tool(nil)
        false
      end

      def onMouseMove(_flags, x, y, view)
        return unless ready?(view)
        if @drag
          p = on_plane(view, x, y, @drag)
          @by = [p[0] - @from[0], p[1] - @from[1]] if p
          @moved ||= Math.hypot(x - @down[0], y - @down[1]) > 4
        else
          @hover = under(view, x, y)
        end
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        return unless ready?(view)
        @drag = under(view, x, y)
        @chosen = @drag && [@drag[:line], @drag[:key]]
        @from = @drag && on_plane(view, x, y, @drag)
        @drag = nil unless @from
        @down = [x, y]
        @by = [0.0, 0.0]
        @moved = false
        view.invalidate
      end

      def onLButtonUp(_flags, _x, _y, view)
        text = @drag
        @drag = nil
        return unless text
        values = @moved ? moved(text, @by) : flipped(text)
        save(text, values) if values
        view.invalidate
      end

      # What to remember of a text that was dragged by d.
      def moved(text, d)
        of = text[:of]
        return { 'by' => [of[:by][0] + d[0], of[:by][1] + d[1]] } unless text[:key][0] == 'side'
        at = text[:parts][0][:at]
        from = [at[0] + d[0] - of[:mid][0], at[1] + d[1] - of[:mid][1]]
        along = from[0] * of[:way][0] + from[1] * of[:way][1]
        off = from[0] * of[:out][0] + from[1] * of[:out][1]
        near = text[:parts][0][:size] * 0.6 # so close to a usual place, it goes there
        along = 0.0 if along.abs < near
        values = { 'along' => along / of[:chord] }
        side = of[:gaps].find { |_, gap| (gap - off).abs < near }
        side ? values.merge('at' => side[0]) : values.merge('off' => off)
      end

      def flipped(text)
        return nil unless text[:key][0] == 'side'
        { 'along' => text[:of][:along], 'at' => text[:of][:at] == 'outside' ? 'inside' : 'outside' }
      end

      def save(text, values)
        line = text[:line]
        Actions.put_text(line, text[:key], values)
        # Only that line is drawn again.
        at = @texts.index { |t| t[:line] == line }
        @texts.reject! { |t| t[:line] == line }
        @texts.insert(at, *texts_of(line))
        @hover = @frames = nil
        @seen = signs
      end

      def onKeyDown(key, _repeat, _flags, view)
        return false unless [46, 8].include?(key) && @chosen # Delete, Backspace
        text = find(@chosen)
        save(text, nil) if text
        view.invalidate
        true
      end

      def onCancel(reason, view)
        return if reason == 2 # Undo: ready? notices
        return view.model.select_tool(nil) unless @drag
        @drag = nil
        view.invalidate
      end

      def getMenu(menu)
        menu.add_item('Put All Texts Back') do
          Actions.put_texts_back(@lines.select(&:valid?))
          read
          Sketchup.active_model.active_view.invalidate
        end
        menu.add_item('Done') { Sketchup.active_model.select_tool(nil) }
      end

      # --- drawing

      def getExtents
        box = Geom::BoundingBox.new
        @lines.each { |l| box.add(l.bounds) if l.valid? }
        @texts.each { |t| box.add(world(t, middle(t))) if t[:line].valid? }
        box
      end

      # In as few calls as possible: there can be hundreds of texts.
      def draw(view)
        Guide.draw(view)
        return if @texts.empty? || @texts.any? { |t| !t[:line].valid? }
        @frames ||= @texts.flat_map { |t| frame(t) }
        view.line_width = 1
        view.drawing_color = 'gray'
        view.draw(GL_LINES, @frames)
        view.draw_points(@texts.map { |t| world(t, middle(t)) }, 7, 2, 'blue')
        show(view, find(@chosen), 'red') if @chosen && !@drag
        show(view, @hover, 'orange') if @hover && !@drag
        show(view, @drag, 'red', @by) if @drag
      end

      def frame(text, d = [0.0, 0.0])
        boxes(text, d).flat_map do |box|
          ring = box.map { |p| world(text, p) }
          ring.zip(ring.rotate(1)).flatten(1)
        end
      end

      def show(view, text, color, d = [0.0, 0.0])
        return unless text
        view.line_width = 3
        view.drawing_color = color
        view.draw(GL_LINES, frame(text, d))
      end
    end
  end
end
