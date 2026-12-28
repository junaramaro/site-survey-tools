# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Taking sides out of a property line. The other sides stay where they are and the line
  # is open there; or, if the person ticked that, the neighbours join and it stays closed.
  module Actions
    module_function

    def join_sides?
      Sketchup.read_default('SiteSurveyTools', 'join_sides', false) == true
    end

    def set_join_sides(p)
      Sketchup.write_default('SiteSurveyTools', 'join_sides', p['on'] == true)
      { 'quiet' => true, 'context' => context }
    end

    # What is left as shapes, each from where it was: one, or more when a side goes out of
    # the middle of an open line. New rows go on from the last one.
    def apart(rows, points, bulges, was, factor)
      n = was ? points.size : points.size - 1
      gone = (0...n).to_a - rows.map { |c| c['row'] }
      rows = rows.partition { |c| c['row'] && c['row'] > gone[0] }.flatten(1) if was # start after a gap
      exact = SurveyMath.rows_of(points, bulges, was, factor, true)
      runs = rows.each_with_object([]) do |c, all|
        before = all.any? && all.last.last['row']
        together = all.any? && (c['row'].nil? || before.nil? || (before + 1) % n == c['row'])
        together ? all.last << c : all << [c]
      end
      runs.map do |run|
        from = points[run[0]['row'] || (was ? (gone[0] + 1) % n : 0)]
        typed = SurveyMath.traverse(run.map { |c| c['keep'].is_a?(Integer) && exact[c['keep']] || c }, from, factor)
        meets = runs.size == 1 && typed['points'].size > 3 && SurveyMath.distance(typed['points'].first, typed['points'].last) < MEETS
        if meets
          { 'points' => typed['points'][0...-1], 'bulges' => typed['bulges'], 'closed' => true }
        else
          { 'points' => typed['points'], 'bulges' => typed['bulges'] + [0.0], 'closed' => false }
        end
      end
    end

    # One undo step. The first part stays in the line, the others become lines like it.
    def place_parts(line, parts, title)
      others = []
      place_line(line, parts[0], title) do
        parts.drop(1).each do |part|
          other = line_like(line)
          points, bulges = shape_in(line, part)
          Builder.close_line(other, points, bulges, part['closed'])
          others << other
        end
      end
      others
    end

    # Group#copy leaves out the name, the tag and the data of a group.
    def line_like(line)
      made = line.copy
      made.make_unique
      made.name = line.name
      made.layer = line.layer
      made.material = line.material
      line.attribute_dictionary(Builder::DICT).each_pair { |key, value| made.set_attribute(Builder::DICT, key, value) }
      made
    end

    def told_apart(parts)
      return describe(parts[0]) if parts.size == 1
      "#{parts.size} separate lines are left. To connect them again, use Draw Lot and click their orange dots."
    end

    # For the Delete key in the model.
    def take_side(line, index)
      points, bulges = shape_of(line)
      was = line.get_attribute(Builder::DICT, 'closed') == true
      n = was ? points.size : points.size - 1
      raise ArgumentError, 'This is the only side. To remove the line, delete it with the Select tool.' if n < 2
      rows = (0...n).reject { |i| i == index }.map { |i| { 'keep' => i, 'row' => i } }
      parts = apart(rows, points, bulges, was, 1.0)
      place_parts(line, parts, 'Remove Side')
      parts
    end
  end
end
