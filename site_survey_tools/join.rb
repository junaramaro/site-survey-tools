# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Two incomplete property lines made into one, and what is missing in a table.
  module Actions
    MEET = 0.02 # metres between ends that count as the same place

    module_function

    # --- what is missing in the table

    # Fills the empty boxes of the table, or gives the shapes to choose from.
    def find_missing(p)
      factor = SurveyMath.unit_factor(p['units'])
      courses = exact_rows(p, factor)
      answers = Missing.solve(courses, factor)
      long = answers.map { |a| SurveyMath.perimeter(a['shape']['points'], a['shape']['bulges'], false) }.max
      if answers[0]['gap'] > [long / 100.0, MEET].max
        raise ArgumentError, "One value is missing, but the lot then still does not close, by #{format('%.2f', answers[0]['gap'])} m. Another side is wrong, or its bearing or length is not known either: type ? there too."
      end
      fits = answers.select { |a| simple?(a) }
      raise ArgumentError, 'What is missing can be worked out, but the sides would cross each other. Check the bearings and the order of the sides.' if fits.empty?
      { 'answers' => fits.map { |a| shown_answer(a) }, 'message' => told_missing(fits) }
    end

    # Rows that were not touched count with all their decimals, not as they are shown.
    def exact_rows(p, factor)
      courses = Array(p['courses']).grep(Hash)
      return courses if courses.none? { |c| c['keep'] }
      rows = joined_rows(p, factor) if p['join']
      unless rows
        line = numbered_lines.find { |g| g.persistent_id == p['pid'] }
        raise ArgumentError, 'That property line is not selected any more. Select it again.' unless line
        rows = SurveyMath.rows_of(*shape_of(line), line.get_attribute(Builder::DICT, 'closed') == true, factor, true)
      end
      courses.map { |c| c['keep'].is_a?(Integer) && rows[c['keep']] || c.reject { |k, _| k == 'keep' } }
    end

    def simple?(answer)
      points = answer['shape']['points'][0...-1]
      return false if points.size < 2
      sound('points' => points, 'bulges' => answer['shape']['bulges'], 'closed' => true)
      true
    rescue ArgumentError
      false
    end

    def shown_answer(answer)
      points = answer['shape']['points']
      bulges = answer['shape']['bulges']
      ties = answer['rows'].count { |c| c['type'].to_s.downcase.start_with?('t') }
      sides = bulges.each_index.map do |i|
        { 'at' => SurveyMath.segment_points(points[i], points[i + 1], bulges[i], 15.0).map { |q| q.map { |v| v.round(3) } },
          'found' => answer['found'].include?(i + ties) }
      end
      { 'fill' => answer['fill'], 'area' => SurveyMath.signed_area(points[0...-1], bulges).abs.round(2), 'sides' => sides }
    end

    def told_missing(fits)
      return "#{fits.size} shapes fit what you typed. Choose the one that looks like your survey." if fits.size > 1
      a = fits[0]
      told = ["Found what was missing, marked green in the table.\nArea: #{format('%.2f', SurveyMath.signed_area(a['shape']['points'][0...-1], a['shape']['bulges']).abs)} sq.m"]
      told << "Closure error: #{format('%.3f', a['gap'])} m" if a['gap'] > 0.002
      told << 'Careful: these two sides run almost the same way, so a small error in a bearing makes a large one in their lengths.' if a['weak']
      told << 'Worked out, not measured: a mistake in another side does not show, so compare it with your survey.'
      told.join("\n")
    end

    # --- two lines into one

    def open_line?(entity)
      Quick.kind_of(entity) == 'line' && !entity.get_attribute(Builder::DICT, 'closed')
    end

    # The two open lines that are selected, the older one first; or nil.
    def open_pair
      return nil unless Sketchup.active_model.selection.size == 2
      lines = numbered_lines
      return nil unless lines.size == 2 && lines.none? { |g| g.get_attribute(Builder::DICT, 'closed') }
      lines.sort_by(&:persistent_id)
    end

    # For the window: the sides of both, to work out what is missing between them.
    def join_state
      pair = open_pair
      return nil unless pair
      shapes = pair.map { |line| shape_of(line) }
      rows = [false, true].map { |turn| rows_of_pair(shapes, turn, 1.0, false) }
      { 'pids' => pair.map(&:persistent_id), 'names' => pair.map(&:name), 'meet' => gaps_between(*shapes).min < MEET,
        'first' => shapes[0][0].size - 1, 'rows' => rows[0].size > MOST_ROWS ? nil : rows }
    end

    def require_pair(pids = nil)
      Builder.step_out
      pair = open_pair
      raise ArgumentError, 'Select two incomplete property lines first. Click one, then hold Ctrl or Shift and click the other.' unless pair
      raise ArgumentError, 'Those are not the lines of the table any more. Select them again.' if pids && pids != pair.map(&:persistent_id)
      raise ArgumentError, 'One of the lines is locked. Unlock it first.' if pair.any?(&:locked?)
      pair
    end

    # Between the ends that would be joined: [last to first, first to first, ...].
    def gaps_between(one, two)
      ends = [one, two].map { |points, _| [points.first, points.last] }
      ends[0].product(ends[1]).map { |a, b| SurveyMath.distance(a, b) }
    end

    def turned(shape)
      Builder.reversed(shape[0], shape[1], false)
    end

    def rows_of_pair(shapes, turn, factor, exact)
      two = turn ? turned(shapes[1]) : shapes[1]
      SurveyMath.rows_of(shapes[0][0], shapes[0][1], false, factor, exact) + SurveyMath.rows_of(two[0], two[1], false, factor, exact)
    end

    def joined_rows(p, factor)
      pair = require_pair(p['join'])
      rows_of_pair(pair.map { |line| shape_of(line) }, p['turn'] == true, factor, true)
    end

    # From the right-click menu: at once if the lines meet, and else the
    # window asks how.
    def join_lines(_p)
      pair = require_pair
      shapes = pair.map { |line| shape_of(line) }
      return join_drawn(nil) if gaps_between(*shapes).min < MEET
      Dialog.show('property/table')
      { 'quiet' => true, 'context' => context }
    end

    # Both stay where they are. Ends that meet are joined, and what is then still open
    # stays open; if none meet, two straight sides are added.
    def join_drawn(_p)
      pair = require_pair
      one, two = pair.map { |line| shape_of(line) }
      made = nil
      ways = [two, turned(two)].map { |t| [t, SurveyMath.distance(one[0].last, t[0].first), SurveyMath.distance(t[0].last, one[0].first)] }
      ways.sort_by { |_, a, b| [[a, b].min < MEET ? 0 : 1, a + b] }.each do |t, a, b|
        begin
          made ||= sound(chain(one, t, a < MEET, b < MEET))
        rescue ArgumentError
          next # the other way round then
        end
      end
      raise ArgumentError, 'These two cannot be joined where they are: the sides would cross each other or enclose nothing. If you know bearings or lengths of the missing sides, use Find the missing sides.' unless made
      merge(pair, made)
      sides = made['closed'] ? "Joined into one closed lot.\n\n" : "Joined into one line. One side is still missing: close it with a straight side, a curve, or draw it.\n\n"
      { 'message' => sides + describe(made, Looks.of(pair[0])['area_as']) + level_note, 'context' => context }
    end

    # one and then two. A gap at only one end stays open; two gaps get straight sides.
    def chain(one, two, meets, closes)
      a, x = one[0], one[1].first(one[0].size - 1)
      b, y = two[0], two[1].first(two[0].size - 1)
      return { 'points' => a[0...-1] + b[0...-1], 'bulges' => x + y, 'closed' => true } if meets && closes
      return { 'points' => a[0...-1] + b, 'bulges' => x + y + [0.0], 'closed' => false } if meets
      return { 'points' => b[0...-1] + a, 'bulges' => y + x + [0.0], 'closed' => false } if closes
      { 'points' => a + b, 'bulges' => x + [0.0] + y + [0.0], 'closed' => true }
    end

    # From the table, once it is complete. The first line stays where it is and the
    # second one moves to where it belongs.
    def join_table(p)
      pair = require_pair(p['join'])
      factor = SurveyMath.unit_factor(p['units'])
      rows = exact_rows(p, factor).reject { |c| Missing.empty?(c) }
      raise ArgumentError, 'Something is still missing in the table. Press Find missing first.' unless Missing.unknowns(rows).empty?
      typed = SurveyMath.traverse(rows, shape_of(pair[0])[0][0], factor)
      long = SurveyMath.perimeter(typed['points'], typed['bulges'], false)
      gap = SurveyMath.distance(typed['points'].first, typed['points'].last)
      if gap > [long / 1000.0, MEET].max
        raise ArgumentError, "The lot does not close: the last side ends #{format('%.2f', gap)} m from corner 1. Put ? for what you are not sure of, and press Find missing."
      end
      made = SurveyMath.close_traverse(typed['points'], typed['bulges'], true)
      raise ArgumentError, 'These sides enclose nothing. The missing sides between the two lines are not in the table.' unless made['closed']
      sound(made)
      merge(pair, made)
      { 'message' => "Joined into one closed lot. The first line stayed where it was.\n\n" + describe(made, Looks.of(pair[0])['area_as']) + level_note, 'context' => context }
    end

    # One undo step. The older line stays, with its name and style.
    def merge(pair, made)
      line, other = pair
      levels = pair.map { |g| g.bounds.min.z }
      @levels = (levels[0] - levels[1]).abs > 0.01 * Builder::M
      place_line(line, made, 'Join Lines') { other.erase! }
    end

    def level_note
      @levels ? "\n\nThe two lines were at different heights. The lot is at the height of the first one." : ''
    end
  end
end
