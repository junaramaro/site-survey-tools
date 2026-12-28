# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # The lots and property lines of the drawing as plain data, for everything that is made
  # of them: descriptions, tables, files, setbacks and the check of the plan.
  module Plots
    module_function

    # What is selected, or else all there is to see. A divided line counts as its lots.
    # closed: only those with an area.
    def picked(closed = true)
      found = seen(Looks.targets('lines', 'selected'), closed)
      found = seen(all, closed) if found.empty?
      raise ArgumentError, 'There are no lots yet. Draw a lot first.' if found.empty?
      found.map { |g| of(g) }
    end

    # Every line and lot that is not hidden, wherever the user is working.
    def all
      Looks.with_lots(Sketchup.active_model.entities.to_a).select { |g| Looks.line?(g) } # rubocop:disable SketchupSuggestions/ModelEntities
    end

    def seen(groups, closed)
      groups.select { |g| g.valid? && !g.hidden? && (!closed || g.get_attribute(Builder::DICT, 'closed')) }
    end

    # { 'pid', 'name', 'closed', 'points' and 'bulges' in survey metres, 'area' }
    def of(group)
      points, bulges = Actions.shape_of(group)
      closed = group.get_attribute(Builder::DICT, 'closed') == true
      { 'pid' => group.persistent_id, 'name' => group.name.to_s, 'closed' => closed, 'points' => points, 'bulges' => bulges,
        'area' => closed ? SurveyMath.signed_area(points, bulges).abs : nil }
    end

    # The sides one after the other, with exact numbers in metres.
    def sides(plot)
      points = plot['points']
      (0...(plot['closed'] ? points.size : points.size - 1)).map do |i|
        a = points[i]
        b = points[(i + 1) % points.size]
        bulge = plot['bulges'][i] || 0.0
        side = { 'from' => i + 1, 'to' => (i + 1) % points.size + 1, 'at' => a, 'end' => b, 'bearing' => SurveyMath.format_bearing(SurveyMath.azimuth(a, b)), 'chord' => SurveyMath.distance(a, b) }
        next side if bulge.abs < 1e-9
        side.merge('radius' => SurveyMath.arc_radius(a, b, bulge), 'arc' => SurveyMath.segment_length(a, b, bulge), 'turn' => bulge > 0 ? 'left' : 'right')
      end
    end

    # The outline in short straight pieces, each with the number of its side:
    # [[from, to, side], ...], counterclockwise.
    def pieces(plot, step = 3.0)
      points, bulges = plot.values_at('points', 'bulges')
      list = points.each_index.flat_map do |i|
        SurveyMath.segment_points(points[i], points[(i + 1) % points.size], bulges[i] || 0.0, step).each_cons(2).map { |a, b| [a, b, i] }
      end
      list = list.select { |a, b, _| SurveyMath.distance(a, b) > 1e-6 }
      SurveyMath.signed_area(points, bulges) < 0 ? list.reverse.map { |a, b, i| [b, a, i] } : list
    end

    # An entity of the drawing by its number, or nil when it is gone.
    def find(pid)
      found = pid && Sketchup.active_model.find_entity_by_persistent_id(pid)
      found if found && found.valid?
    end

    def ask_file(title, name)
      path = UI.savepanel(title, '', name)
      return unless path
      path = path.tr('\\', '/')
      File.extname(path).empty? ? path + File.extname(name) : path
    end

    def write(path, text)
      File.open(path, 'wb') { |f| f.write(text) }
    rescue SystemCallError
      raise ArgumentError, 'That file could not be written. If it is open in Excel or another program, close it there and try again.'
    end
  end
end
