# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Tells what to do next: in the status bar, as SketchUp's own tools do, and in a small
  # box in the corner of the drawing, where somebody new will see it.
  module Guide
    WIDTH = 62 # letters on a line
    PLACE = 14 # pixels from the corner

    module_function

    def on?
      @on = Sketchup.read_default('SiteSurveyTools', 'hints', true) != false if @on.nil?
      @on
    end

    def on=(value)
      @on = value ? true : false
      Sketchup.write_default('SiteSurveyTools', 'hints', @on)
      Sketchup.active_model.active_view.invalidate
    end

    NAMES = { 'draw_lot' => 'DrawLot', 'complete_lot' => 'CompleteLot', 'edit_line' => 'EditLine', 'edit_texts' => 'EditTexts', 'divide' => 'DivideLot', 'edit_points' => 'EditPoints', 'place_labels' => 'PlaceLabel', 'inspect' => 'InspectPoints',
              'pick_solids' => 'Cut', 'draw_void' => 'Cut', 'choose' => 'Choose', 'remove_lot' => 'RemoveLot', 'read_area' => 'ReadArea', 'measure' => 'Measure' }.freeze

    # Class name of the tool that runs in this model, for the buttons.
    def tool
      @tool if @tool_in == Sketchup.active_model
    end

    def running(name)
      @tool = NAMES[name]
      @tool_in = @tool && Sketchup.active_model
    end

    # The first sentence is the step; what follows are the choices.
    def say(text)
      @text = text.to_s.strip
      Sketchup.status_text = @text
    end

    def text
      @text.to_s
    end

    def lines
      step, rest = text.split(/(?<=[.!?])\s+(?=[A-Z])/, 2)
      return [] unless step
      [[step, true]].flat_map { |t, big| wrap(t).map { |l| [l, big] } } + wrap(rest.to_s).map { |l| [l, false] }
    end

    def wrap(text)
      text.split.each_with_object([]) do |word, all|
        all.empty? || all.last.size + word.size + 1 > WIDTH ? all << word.dup : all.last << ' ' << word
      end
    end

    # Called first by the draw of every tool.
    def draw(view)
      return unless on? && !text.empty?
      # Before SketchUp 2025 the screen is counted in its real dots.
      k = Sketchup.version.to_i < 25 && UI.respond_to?(:scale_factor) ? UI.scale_factor : 1.0
      rows = lines
      wide = rows.map { |l, big| l.size * (big ? 7.6 : 6.6) }.max * k + 22 * k
      high = (rows.size * 18 + 14) * k
      corner = PLACE * k
      box = [[0, 0], [wide, 0], [wide, high], [0, high]].map { |x, y| Geom::Point3d.new(corner + x, corner + y, 0) }
      view.drawing_color = Sketchup::Color.new(36, 68, 58, 225)
      view.draw2d(GL_QUADS, box)
      rows.each_with_index do |(line, big), i|
        at = Geom::Point3d.new(corner + 11 * k, corner + (7 + i * 18) * k, 0)
        view.draw_text(at, line, Tools.text_style(big ? 'white' : Sketchup::Color.new(196, 218, 206), big ? 10 : 9, big))
      end
    end
  end
end
