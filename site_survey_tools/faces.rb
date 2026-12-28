# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # A face inside a line or lot, and the way to read its area in SketchUp's Entity Info.
  module Actions
    module_function

    # Whether what is selected has faces inside; nil where there can be none.
    def face_state(groups)
      groups = groups.select { |g| g.get_attribute(Builder::DICT, 'closed') }
      groups.empty? ? nil : groups.all? { |g| Looks.of(g)['face'] == true }
    end

    # Entity Info shows one thing at a time.
    def one_to_read?
      !Builder.subdivision.nil? || numbered_lines.size == 1
    end

    def face_in(group)
      group.entities.grep(Sketchup::Face).first
    end

    # Puts a face inside the selected lines, or all lots of the subdivision, or takes it away.
    def set_face(p)
      on = p['on'] == true
      Builder.step_out
      sub = Builder.subdivision
      if sub
        plan = sub['plan'].merge('options' => sub['plan']['options'].merge('face' => on))
        made = save_plan({ 'sub' => sub }, plan, on ? 'Face Inside' : 'No Face Inside', { redraw: { 'face' => on } })['lots'].values
        Tools::Slicer.active.reload if Tools::Slicer.active
      else
        made = require_numbered.select { |g| g.get_attribute(Builder::DICT, 'closed') }
        raise ArgumentError, Builder::OPEN_LINE if made.empty?
        Builder.operation(on ? 'Face Inside' : 'No Face Inside') { made.each { |g| own_face(g, on) } }
      end
      without = on ? made.reject { |g| face_in(g) } : []
      raise ArgumentError, no_face(without) unless without.empty?
      { 'quiet' => true, 'context' => context }
    end

    def own_face(group, on)
      look = Looks.of(group)
      own = (look['own'] || {}).merge('face' => on)
      Looks.redraw_line(group, look.merge(own).merge('own' => own))
    end

    def no_face(groups)
      "SketchUp could not make a face in #{groups.first(3).map(&:name).join(', ')}#{' and others' if groups.size > 3}. " \
        'Its sides may touch or cross each other. The area on the label is still right.'
    end

    # Opens the line or lot and selects its face, for Entity Info. With several lots
    # the one is clicked first. A face is made if there is none.
    def check_area(p)
      Builder.step_out
      sub = Builder.subdivision
      if sub
        lot = p['id'] ? sub['lots'][p['id'].to_i] : (sub['lots'].values.first if sub['lots'].size == 1)
        unless lot
          raise ArgumentError, 'That lot is no longer there' if p['id']
          Sketchup.active_model.select_tool(Tools::ReadArea.new(slicing))
          return { 'quiet' => true }
        end
      else
        lines = require_numbered
        raise ArgumentError, 'Select one property line first' if lines.size > 1
        lot = lines[0]
        raise ArgumentError, Builder::OPEN_LINE unless lot.get_attribute(Builder::DICT, 'closed')
      end
      show_face(lot)
    end

    def show_face(group)
      Builder.operation('Face Inside') { own_face(group, true) } unless face_in(group)
      face = face_in(group)
      raise ArgumentError, no_face([group]) unless face
      Sketchup.active_model.select_tool(nil)
      told = "#{group.name}: #{format('%.2f', group.get_attribute(Builder::DICT, 'area_m2').to_f)} sq.m. "
      return { 'message' => "#{told}\nTo see it in Entity Info, double-click #{group.name} until it opens, then click its face." } unless enter(group)
      Builder.select([face])
{ 'message' => "#{told}\nIts face is selected: read its area in Entity Info, in the units of your model. No Entity Info in sight? Right-click the face and choose it. " \
                     'Curves are drawn as short straight pieces, so there the area can be a little less.' }
    end

    # Opens a group as double-clicks do. Not possible from here before SketchUp 2020.
    def enter(group)
      model = Sketchup.active_model
      return false unless model.respond_to?(:active_path=)
      path = [group]
      while (outer = Builder.around(path[0]))
        path.unshift(outer)
      end
      Quick.expected(group)
      model.active_path = path # rubocop:disable SketchupSuggestions/Compatibility
      true
    rescue ArgumentError, TypeError # such as something locked
      false
    end
  end

  module Tools
    # Click a lot to read its area in Entity Info. Picks as Remove a Lot does.
    class ReadArea < RemoveLot
      def activate
        ReadArea.active = self
        Dialog.tool_changed('read_area')
        changed
      end

      def deactivate(view)
        ReadArea.active = nil if ReadArea.active == self
        Dialog.tool_changed(nil)
        view.invalidate
      end

      def changed
        status
        Sketchup.active_model.active_view.invalidate
      end

      def status
        Guide.say('Click the lot whose area you want to see in Entity Info. Esc to cancel.')
      end

      def onMouseMove(_flags, x, y, view)
        over = lot_under(view, x, y)
        view.tooltip = over ? "#{name_of(over)}: #{format('%.2f sq.m', @lots[over]['area'])}" : ''
        return if over == @over
        @over = over
        view.invalidate
      end

      def onLButtonDown(_flags, x, y, view)
        attempt(view) do
          found = lot_under(view, x, y)
          raise ArgumentError, 'Click inside one of the lots' unless found
          # Opened once this click is over: SketchUp still works with it.
          UI.start_timer(0, false) { Quick.run('check_area', { 'id' => found }) }
        end
      end

      def onReturn(_view)
        nil
      end
    end
  end
end
