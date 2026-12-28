# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  module Tools
    # Takes a lot out of a subdivision. First the lot, then who gets its land: chosen in
    # the window or by a click on that lot. Shows what comes out before it is done.
    class RemoveLot
      prepend Held
      class << self
        include Running
      end

      attr_reader :id, :key

      # gone: numbers of lots that were deleted with SketchUp's own Delete.
      def initialize(work, id = nil, gone = [])
        @work = work
        @gone = gone
        @lots = Slices.evaluate(work['plan'])[0]
        @text = work['sub']['box'] && work['sub']['box'].get_attribute(Builder::DICT, 'plan')
        @choices = []
        choose_lot(id) if id
      end

      def activate
        RemoveLot.active = self
        Dialog.tool_changed('remove_lot')
        changed
      end

      def deactivate(view)
        RemoveLot.active = nil if RemoveLot.active == self
        Dialog.tool_changed(nil)
        Dialog.context_changed
        view.invalidate
      end

      def resume(view)
        status
        view.invalidate
      end

      def suspend(view)
        view.invalidate
      end

      def choose_lot(id)
        @choices = Slices.choices(@work['plan'], id)
        @id = id
        near = @choices.reject { |c| c['key'] == 'out' }
        # With one neighbour there is little to ask.
        choose(near.size == 1 ? near[0]['key'] : nil)
      end

      def choose(key)
        @key = @choices.any? { |c| c['key'] == key } ? key : nil
        @after = @key && Slices.evaluate(choice['plan'])[0]
      end

      def choice
        @choices.find { |c| c['key'] == @key }
      end

      def name_of(id)
        lot = @work['sub']['lots'][id]
        lot && lot.valid? && !lot.name.empty? ? lot.name : "Lot #{id}"
      end

      def deleted?
        @gone.include?(@id)
      end

      # What the window shows.
      def state
        return { 'lot' => nil, 'choices' => [], 'key' => nil, 'deleted' => false } unless @id
        rows = @choices.map { |c| { 'key' => c['key'], 'label' => label(c), 'told' => told(c) } }
        { 'lot' => name_of(@id), 'area' => @lots[@id]['area'], 'choices' => rows, 'key' => @key, 'deleted' => deleted? }
      end

      def label(c)
        names = c['to'].map { |n| name_of(n) }
        case c['key']
        when 'out' then 'No lot: a road, park or open space'
        when 'share' then "#{names[0]} and #{names[1]} share it equally"
        else "#{names[0]} gets all of it"
        end
      end

      def told(c)
        return format('%.2f sq.m belongs to no lot.', @lots[@id]['area']) if c['key'] == 'out'
        c['changes'].map { |n, (before, after)| "#{name_of(n)}: #{format('%.2f', before)} to #{format('%.2f', after)} sq.m." }.join(' ')
      end

      def changed
        status
        Dialog.removing_changed(state)
        Sketchup.active_model.active_view.invalidate
      end

      def status
        Guide.say(
          if @id.nil? then 'Click the lot to remove. Esc to cancel.'
          elsif @key then "#{told(choice)} Press Enter to remove #{name_of(@id)}. Click another lot to change who gets it. Esc to cancel."
          else
            "Who gets the land of #{name_of(@id)}? Click a green lot, or choose in the panel. Esc to cancel."
          end
        )
      end

      # Undo and other tools can change the lots while this waits.
      def ready?
        box = @work['sub']['box']
        box.nil? || (box.valid? && box.get_attribute(Builder::DICT, 'plan') == @text)
      end

      def attempt(view)
        return view.model.select_tool(nil) unless ready?
        yield
      rescue ArgumentError => e
        Dialog.tell(e.message)
      ensure
        view.invalidate
      end

      def lot_under(view, x, y)
        back = @work['frame'].inverse
        eye, dir = view.pickray(x, y)
        a = eye.transform(back)
        b = eye.offset(dir, 1000.0).transform(back)
        drop = b.z.to_f - a.z.to_f
        return nil if drop.abs < 1e-6
        t = (@work['plan']['z'] - a.z.to_f) / drop
        Slices.lot_at(@lots, [Tools.metres(a.x.to_f + (b.x.to_f - a.x.to_f) * t), Tools.metres(a.y.to_f + (b.y.to_f - a.y.to_f) * t)])
      end

      def onMouseMove(_flags, x, y, view)
        over = lot_under(view, x, y)
        over = nil if @id && @choices.none? { |c| c['key'] == over.to_s }
        view.tooltip = over ? (@id ? "#{name_of(over)} gets it" : "Remove #{name_of(over)}") : ''
        return if over == @over
        @over = over
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        attempt(view) do
          found = lot_under(view, x, y)
          if @id.nil?
            raise ArgumentError, 'Click inside one of the lots' unless found
            choose_lot(found)
          elsif found && found != @id
            raise ArgumentError, "#{name_of(found)} does not lie beside #{name_of(@id)}" unless @choices.any? { |c| c['key'] == found.to_s }
            choose(found.to_s)
          end
          changed
        end
      end

      def onReturn(view)
        attempt(view) do
          raise ArgumentError, @id ? 'Choose who gets the land first' : 'Click the lot to remove first' unless @key
          Dialog.told(Actions.remove_lot({}))
        end
      end

      def onCancel(reason, view)
        view.model.select_tool(nil) unless reason == 2 && ready?
      end

      # --- drawing

      def world(p)
        Builder.plan_point(@work['plan'], p).transform(@work['frame'])
      end

      def ring(lot)
        SurveyMath.outline(lot['points'], lot['bulges'], true).map { |p| world(p) }
      end

      def getExtents
        box = Geom::BoundingBox.new
        @work['plan']['points'].each { |p| box.add(world(p)) }
        box
      end

      def draw(view)
        Guide.draw(view)
        return unless ready?
        @choices.each { |c| c['to'].each { |n| outline(view, @lots[n], 'green', 2) } } if @id && !@key
        outline(view, @lots[@over], 'orange', 5) if @over
        return unless @id
        choice['to'].each { |n| result(view, n) } if @key
        view.line_stipple = '-'
        outline(view, @lots[@id], 'red', 4)
        view.line_stipple = ''
      end

      def outline(view, lot, color, width)
        line = ring(lot)
        view.line_width = width
        view.drawing_color = color
        view.draw(GL_LINE_STRIP, line + [line[0]])
      end

      def result(view, id)
        lot = @after[id]
        outline(view, lot, 'green', 5)
        middle = Builder.roomiest(lot['points'], lot['bulges'], 6)[0]
        view.draw_text(view.screen_coords(world(middle)), "#{name_of(id)}\n#{format('%.2f sq.m', lot['area'])}", Tools.text_style('green', 12, true))
      end

      # --- done

      # The plan as chosen, and what to tell about it.
      def answer
        raise ArgumentError, @id ? 'Choose who gets the land first' : 'Click the lot to remove first' unless @key
        raise ArgumentError, 'The subdivision was changed meanwhile. Choose the lot again.' unless ready?
        name = deleted? ? 'The deleted lot is settled' : "#{name_of(@id)} removed"
        { 'work' => @work, 'plan' => choice['plan'], 'message' => "#{name}. #{told(choice)}\nThe other lots stay as they are. Undo brings it back.", 'others' => @gone - [@id] }
      end

      def put_back
        { 'work' => @work, 'plan' => @work['plan'], 'others' => @gone - [@id] }
      end
    end
  end
end
