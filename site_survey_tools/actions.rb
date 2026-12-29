# encoding: UTF-8
# frozen_string_literal: true

# What the dialog buttons do. Each action takes a Hash of form values and
# returns a Hash that the dialog displays.
module SiteSurveyTools
  module Actions
    module_function

    def boundaries(p)
      factor = SurveyMath.unit_factor(p['units'])
      adjust = p['adjust'] != false
      case p['source']
      when 'table'
        courses = (p['courses'] || []).reject { |c| c['bearing'].to_s.strip.empty? && c['distance'].to_s.strip.empty? }
        e = SurveyMath.field(p['start_e'], 'Start Easting')
        n = SurveyMath.field(p['start_n'], 'Start Northing')
        raise ArgumentError, 'Enter both Start Easting and Start Northing, or neither' if e.nil? != n.nil?
        start = e && n ? [e * factor, n * factor] : Builder.start_point
        t = SurveyMath.traverse(courses, start, factor)
        closed = SurveyMath.close_traverse(t['points'], t['bulges'], adjust)
        [closed.merge('tie' => t['tie'])]
      when 'csv'
        data = Readers.boundary_from_csv(Readers.read_text(require_file(p)))
        if data['kind'] == 'courses'
          boundaries(p.merge('source' => 'table', 'courses' => data['courses']))
        else
          pts = data['points'].map { |x, y| [x * factor, y * factor] }
          pts.pop if pts.size > 3 && SurveyMath.distance(pts.first, pts.last) < 0.005
          [{ 'points' => pts, 'bulges' => Array.new(pts.size, 0.0), 'closed' => pts.size > 2, 'tie' => [] }]
        end
      when 'dxf'
        dxf_boundaries(p, factor)
      when 'selection'
        [Builder.boundary_from_edges(p['close'] == true)]
      else
        raise ArgumentError, 'Choose a source'
      end
    end

    def dxf_boundaries(p, factor)
      entities = Readers.dxf_entities(Readers.read_text(require_file(p)))
      entities = Readers.filter_layer(entities, p['layer'])
      polys = entities.select { |e| e['type'] == 'POLYLINE' && e['points'].size > 1 }
      found = polys.map do |e|
        pts = e['points'].map { |q| [q[0] * factor, q[1] * factor] }
        bulges = e['bulges'].dup
        closed = e['closed']
        if pts.size > 2 && SurveyMath.distance(pts.first, pts.last) < 0.005
          pts.pop
          closed = true
          bulges.pop
        end
        { 'points' => pts, 'bulges' => bulges, 'closed' => closed && pts.size > 1, 'tie' => [] }
      end
      if found.empty?
        lines = entities.select { |e| e['type'] == 'LINE' }
        raise ArgumentError, 'No polylines or lines found in the DXF' if lines.empty?
        found = lines.map do |e|
          { 'points' => e['points'].map { |q| [q[0] * factor, q[1] * factor] },
            'bulges' => [0.0, 0.0], 'closed' => false, 'tie' => [] }
        end
      end
      if found.size > 200
        raise ArgumentError, "#{found.size} lines found. Enter a layer name to pick only the boundary."
      end
      note = Readers.skipped_note(entities)
      found.last['note'] = note if note
      found
    end

    def describe(b, units = nil)
      per = SurveyMath.perimeter(b['points'], b['bulges'], b['closed'])
      lines = ["Corners: #{b['points'].size}", "Perimeter: #{Units.length(per, 3)}"]
      if b['closed']
        area = SurveyMath.signed_area(b['points'], b['bulges']).abs
        lines << "Area: #{Units.area(area, 3)} (#{Units.feet? ? format('%.4f acres', area / Units::FOOT**2 / 43_560.0) : format('%.4f ha', area / 10_000.0)})"
        lines << "Shown as: #{Builder.area_text(area, units)}" if %w[ft2 acre m2_ft2].include?(units)
      else
        lines << 'Open line (does not close, so no area)'
        side = SurveyMath.missing_side(b['points'])
        lines << "Missing to close it: #{side[0]}, #{Units.length(side[1], 3)}" if side
      end
      if b['misclosure']
        lines << "Closure error: #{Units.length(b['misclosure'], 4)}"
        lines << "Precision: 1 : #{b['precision'].round}" if b['precision']
      end
      lines << b['note'] if b['note']
      lines.join("\n")
    end

    def check_boundary(p)
      list = boundaries(p)
      { 'message' => list.map { |b| describe(b, p['area_as']) }.join("\n\n") }.merge(missing_row(p, list))
    end

    # For the table: the row that is missing, in the units of the table.
    def missing_row(p, list)
      open = p['source'] == 'table' && !list[0]['closed']
      side = open && SurveyMath.missing_side(list[0]['points'])
      { 'missing' => side ? { 'bearing' => side[0], 'distance' => format('%.3f', side[1] / SurveyMath.unit_factor(p['units'])) } : nil }
    end

    MOST_ROWS = 200 # more sides than this are better edited in the model

    # The sides of the selected property line, for the table; nil unless there is one.
    def sides_state
      lines = numbered_lines
      return nil unless lines.size == 1
      line = lines[0]
      points, bulges = shape_of(line)
      closed = line.get_attribute(Builder::DICT, 'closed') == true
      count = closed ? points.size : points.size - 1
      { 'pid' => line.persistent_id, 'name' => line.name, 'closed' => closed, 'count' => count,
        'area' => closed ? SurveyMath.signed_area(points, bulges).abs : nil,
        'rows' => count > MOST_ROWS ? nil : SurveyMath.rows_of(points, bulges, closed) }
    end

    def shape_of(line)
      Builder.real_shape(JSON.parse(line.get_attribute(Builder::DICT, 'boundary')), Builder.world_of(line))
    end

    # What was typed over the sides of the selected line. Rows know the side they were
    # filled with ('row'), and have 'keep' when they were not touched. A side that is
    # typed gets exactly that size, and the ones next to it follow, so that the lot stays
    # closed. Only when all sides are typed they may not meet; then the person chooses:
    # 'last', 'spread' or 'open'. 'open' also leaves the place of a removed side open.
    def update_line(p)
      line = numbered_lines.find { |g| g.persistent_id == p['pid'] }
      raise ArgumentError, 'That property line is not selected any more. Select it again.' unless line && numbered_lines.size == 1
      points, bulges = shape_of(line)
      was = line.get_attribute(Builder::DICT, 'closed') == true
      rows = typed_rows(p)
      if rows.map { |c| c['row'] }.compact.size < (was ? points.size : points.size - 1) && (!was || p['how'] == 'open')
        parts = apart(rows, points, bulges, was, SurveyMath.unit_factor(p['units']))
        return { 'message' => told_apart(parts), 'unmet' => nil } if p['check']
        place_parts(line, parts, 'Edit Property Line')
        return { 'message' => "Changed. The other sides stayed where they were.\n\n#{told_apart(parts)}", 'unmet' => nil, 'context' => context }
      end
      made, told = was && p['how'].nil? ? followed(rows, points, bulges, p['units']) : nil
      made ||= chained(p, rows, points, bulges, was)
      return made if made['unmet']
      text = [told, describe(made, Looks.of(line)['area_as'])].compact.join("\n\n")
      return { 'message' => text, 'unmet' => nil } if p['check']
      place_line(line, made, 'Edit Property Line')
      { 'message' => "Changed.\n\n#{text}", 'unmet' => nil, 'context' => context }
    end

    def typed_rows(p)
      rows = (p['courses'] || []).reject { |c| c['bearing'].to_s.strip.empty? && c['distance'].to_s.strip.empty? && c['keep'].nil? }
      raise ArgumentError, 'All sides are taken away. Use Put back, or delete the line in the model.' if rows.empty?
      raise ArgumentError, 'A tie belongs to a new line. Choose Line or Curve here.' if rows.any? { |c| c['type'] == 'tie' }
      rows.map { |c| c.merge('row' => c['row'] || c['keep']) }
    end

    # A closed lot with other sides: [shape, what followed], or nil when nothing can follow.
    def followed(rows, points, bulges, units)
      ids = points.each_index.to_a
      (ids - rows.map { |c| c['row'] }).reverse_each do |gone|
        k = ids.index(gone)
        points, bulges = Outline.without_side(points, bulges, k)
        ids.delete_at(k)
      end
      # New sides come after the last one, and end at corner 1.
      rows.count { |c| c['row'].nil? }.times do
        points += [points[0].dup]
        bulges += [0.0]
      end
      was = points
      ends = {}
      bulges = bulges.dup
      rows.each_with_index do |c, i|
        next if c['keep']
        side = one_side(c, i, points[i], units)
        ends[i] = side[0]
        bulges[i] = side[1]
      end
      points = Outline.fit(points, ends)
      return nil unless points
      made = sound('points' => points, 'bulges' => bulges, 'closed' => true)
      [made, told_followed(was, made, ends)]
    end

    # [from start to end, bulge] of a typed row.
    def one_side(row, index, from, units)
      raise ArgumentError, "Side #{index + 1}: type the bearing of the curve too" if row['bearing'].to_s.strip.empty?
      made = SurveyMath.traverse([row], from, SurveyMath.unit_factor(units))
      to = made['points'].last
      [[to[0] - from[0], to[1] - from[1]], made['bulges'][0]]
    rescue ArgumentError => e # it only saw one course
      raise ArgumentError, e.message.sub(/\ACourse 1\b/, "Side #{index + 1}")
    end

    def told_followed(was, made, ends)
      now = made['points']
      n = now.size
      moved = (0...n).reject { |i| ends[i] }.select { |i| [i, (i + 1) % n].any? { |k| SurveyMath.distance(was[k], now[k]) > 0.0005 } }
      return nil if moved.empty?
      rows = SurveyMath.rows_of(now, made['bulges'], true)
      list = moved.first(3).map { |i| "side #{i + 1} is now #{rows[i]['bearing']}, #{Units.length(rows[i]['distance'].to_f, 3)}" }
      "To keep the lot closed, #{list.join('; ')}#{moved.size > 3 ? '; and more' : ''}."
    end

    # One side after the other from corner 1.
    def chained(p, rows, points, bulges, was)
      factor = SurveyMath.unit_factor(p['units'])
      exact = SurveyMath.rows_of(points, bulges, was, factor, true)
      rows = rows.map { |c| c['keep'].is_a?(Integer) && exact[c['keep']] || c }
      typed = SurveyMath.traverse(rows, points[0], factor)
      met(typed['points'], typed['bulges'], was, p['how'])
    end

    MEETS = 0.005 # metres; bearings are typed in whole seconds

    def met(points, bulges, was, how)
      side = SurveyMath.missing_side(points)
      gap = SurveyMath.distance(points.first, points.last)
      if points.size > 2 && gap < MEETS
        made = { 'points' => points[0...-1], 'bulges' => bulges, 'closed' => true }
      elsif !was || how == 'open'
        made = { 'points' => points, 'bulges' => bulges + [0.0], 'closed' => false }
      elsif how == 'spread'
        made = SurveyMath.close_traverse(points, bulges, true)
      elsif how == 'last' && points.size > 3
        made = { 'points' => points[0...-1], 'bulges' => bulges, 'closed' => true }
      else
        far = gap > SurveyMath.perimeter(points, bulges, false) / 100.0
        return { 'unmet' => { 'gap' => format('%.3f', gap), 'bearing' => side ? side[0] : '', 'spread' => !far, 'last' => points.size > 3 },
                 'warn' => true, 'message' => "Not changed yet: the last side ends #{Units.length(gap, 3)} away from corner 1. Choose how to close the lot." }
      end
      sound(made)
    end

    # Refuses what cannot be a property line.
    def sound(made)
      shape = Sketch.new
      shape.append(made['points'].map(&:dup), made['bulges'].first(made['closed'] ? made['points'].size : made['points'].size - 1), made['closed'])
      raise ArgumentError, 'Not changed: the sides would cross each other' unless shape.crossings.empty?
      raise ArgumentError, 'Not changed: these corners enclose nothing' if made['closed'] && SurveyMath.signed_area(made['points'], made['bulges']).abs < 0.01
      made
    end

    # made: in survey metres, where the line is in the model.
    # A block is part of the same undo step.
    def place_line(line, made, title)
      points, bulges = shape_in(line, made)
      Builder.operation(title) do
        yield if block_given?
        Builder.close_line(line, points, bulges, made['closed'])
      end
      select_only([line])
    end

    # A shape in survey metres, in the inches and directions inside of a line.
    def shape_in(line, made)
      place = Builder.world_of(line)
      back = place.inverse
      height = JSON.parse(line.get_attribute(Builder::DICT, 'boundary'))['points'][0]
      z = Geom::Point3d.new(*height).transform(place).z
      points = made['points'].map do |q|
        at = Builder.to_model(q[0], q[1])
        Geom::Point3d.new(at.x, at.y, z).transform(back).to_a.map(&:to_f)
      end
      flipped = (place.xaxis * place.yaxis) % place.zaxis < 0
      [points, flipped ? made['bulges'].map { |b| -b } : made['bulges']]
    end

    # For dragging sides and corners in the model.
    def edit_line(_p)
      lines = require_numbered
      raise ArgumentError, 'Select one property line at a time to edit it' unless lines.size == 1
      Tools.choose(Tools::EditLine.new(lines[0]))
      { 'quiet' => true }
    end

    # Corners in metres within the group of the line, from the tool that drags them.
    def move_corners(line, corners, bulges, closed, level, title = 'Move Corner')
      sound('points' => corners, 'bulges' => bulges, 'closed' => closed)
      points = corners.map { |q| [q[0] * Builder::M, q[1] * Builder::M, level * Builder::M] }
      Builder.operation(title) { Builder.close_line(line, points, bulges, closed) }
    end

    # For dragging the texts of property lines or lots.
    def edit_texts(_p)
      Builder.step_out
      sub = Builder.subdivision
      if sub && sub['box'] && sub['box'].definition.instances.size > 1 # a copy gets lots of its own
        Builder.operation('Edit Texts') { sub = Builder.gather(sub) }
      end
      lines = sub ? sub['lots'].sort.map(&:last) : require_numbered
      tool = Tools::EditTexts.new(lines)
      raise ArgumentError, 'There are no texts to move. Turn them on first: right-click the line, Label, or see Style.' if tool.texts.empty?
      Tools.choose(tool)
      { 'quiet' => true }
    end

    def put_text(line, key, values)
      Builder.operation(values ? 'Move Text' : 'Put Text Back') { Texts.put(line, key, values) }
    end

    # A new name for a property line or a lot. The name is shown then, too.
    def name_line(line, name)
      name = name.to_s.strip
      raise ArgumentError, 'Type a name' if name.empty?
      Builder.operation('Change Name') do
        line.name = name
        look = Looks.of(line)
        own = look['own'] || {}
        shown = [own['caption'], look['caption']].find { |c| !c.to_s.empty? } || (Builder.lot_data(line) ? 'both' : 'area')
        own = own.merge('caption' => 'both') if shown == 'area'
        Looks.redraw_line(line, look.merge(own).merge('own' => own))
      end
    end

    # A side of a property line, as typed over its text: see update_line.
    def type_side(line, index, bearing, distance)
      select_only([line])
      state = sides_state
      raise ArgumentError, 'This line has too many sides for that. Use Edit Lines.' unless state && state['rows']
      rows = state['rows'].each_index.map { |i| { 'keep' => i, 'row' => i } }
      rows[index] = state['rows'][index].merge('row' => index, 'bearing' => bearing, 'distance' => distance)
      update_line('pid' => line.persistent_id, 'courses' => rows, 'units' => 'm')
    end

    def put_texts_back(lines)
      lines = lines.reject { |l| Texts.read(l).empty? }
      return if lines.empty?
      Builder.operation('Put Texts Back') do
        lines.each do |l|
          Texts.write(l, [])
          Looks.redraw_line(l, Looks.of(l))
        end
      end
    end

    def deselect(_p)
      Sketchup.active_model.selection.clear
      { 'quiet' => true, 'context' => context }
    end

    # Closes the selected open property lines with a straight side.
    def close_line(_p)
      lines = require_numbered.reject { |g| g.get_attribute(Builder::DICT, 'closed') }
      raise ArgumentError, 'That property line is closed already' if lines.empty?
      made = lines.map { |line| closing(line) }
      Builder.operation('Close the Lot') do
        lines.zip(made).each { |line, (points, bulges, _)| Builder.close_line(line, points, bulges) }
      end
      sides = made.map(&:last).compact
      told = sides.map { |bearing, long| "#{bearing}, #{Units.length(long, 3)}" }.join('; ')
      { 'message' => (sides.empty? ? 'Closed: its ends were at the same place.' : "Closed with a straight side: #{told}. If your survey has another side there, press Undo and add that one instead."),
        'context' => context }
    end

    # For drawing the missing sides by hand; shape 'arc' for one curve between the ends.
    def draw_missing(p)
      lines = require_numbered.reject { |g| g.get_attribute(Builder::DICT, 'closed') }
      raise ArgumentError, lines.empty? ? 'That property line is closed already' : 'Select one property line at a time to draw its missing side' unless lines.size == 1
      Tools.choose(Tools::CompleteLot.new(lines[0], p['shape'] == 'arc' ? 'arc' : 'line'))
      { 'quiet' => true }
    end

    # Puts the drawn sides into the property line, in one undo step.
    # other: a line that is part of it now, and goes.
    def complete(line, points, bulges, closed, other = nil)
      Builder.operation(other ? 'Join Lines' : closed ? 'Close the Lot' : 'Extend Property Line') do
        other.erase! if other
        Builder.close_line(line, points, bulges, closed)
      end
      select_only([line])
      area = line.get_attribute(Builder::DICT, 'area_m2')
      Dialog.tell(area ? "Lot closed: #{Units.area(area)}." : other ? 'The two lines are one now. It is still open.' : 'Sides added. The line is still open.')
    end

    # Corners and curves of an open line once it is closed, and the side that is added.
    def closing(line)
      data = JSON.parse(line.get_attribute(Builder::DICT, 'boundary'))
      points = data['points']
      raise ArgumentError, 'A line with one side cannot be closed. Draw at least two sides.' if points.size < 3
      flat = points.map { |p| Builder.to_survey(Geom::Point3d.new(*p))[0, 2] }
      side = SurveyMath.missing_side(flat)
      unless side
        points = points[0...-1]
        flat = flat[0...-1]
      end
      bulges = data['bulges'].first(data['points'].size - 1)
      bulges += [0.0] if side
      shape = Sketch.new
      shape.append(flat, bulges, true)
      raise ArgumentError, 'A straight side between the ends would cross another side. Move or check the corners first.' unless shape.crossings.empty?
      raise ArgumentError, 'These corners lie on one line, so there is no lot to close' if SurveyMath.signed_area(flat, bulges).abs < 0.01
      [points, bulges, side]
    end

    def create_boundary(p)
      list = boundaries(p)
      options = { 'labels' => p['labels'] != false, 'name' => p['name'], 'area_as' => p['area_as'],
                  'text_height' => p['text_height'], 'elevation' => p['elevation'] }
      options['face'] = true if p['face'] == true
      groups = Builder.operation('Create Property Line') do
        list.map { |b| Builder.property_line(b, options) }
      end
      model = Sketchup.active_model
      model.selection.clear
      model.selection.add(groups)
      model.active_view.zoom(groups)
      shown = list.first(5)
      shown << list.last if list.size > 5 && list.last['note']
      { 'message' => "Created #{groups.size} property line(s).\n\n" +
                     (shown.map { |b| describe(b, p['area_as']) } + [Builder.far_note(groups.first)]).compact.join("\n\n") }
    end

    # A property line that was drawn in the model. points: as they are there.
    def draw_line(points, bulges, closed)
      line = nil
      Builder.operation('Draw Lot') do
        height = Builder.elevation_of(points[0].z)
        Builder.ensure_origin([0.0, 0.0], true)
        line = Builder.property_line({ 'points' => points.map { |p| Builder.to_survey(p)[0, 2] }, 'bulges' => bulges, 'tie' => [],
                                       'closed' => closed, 'in_place' => true }, { 'elevation' => height.to_s })
      end
      select_only([line])
      line
    end

    # --- commands that start in the drawing

    # From the first page of the window: the same as the buttons of the toolbar.
    def start(p)
      found = Quick.commands.compact.find { |c| c[1] == p['what'] }
      raise ArgumentError, "There is no command called #{p['what']}" unless found
      found[4].call
      { 'quiet' => true }
    end

    def draw_lot(_p)
      Tools.choose(Tools::DrawLot.new)
      { 'quiet' => true }
    end

    def divide_lot(_p)
      Tools.choose(Tools::DivideLot.new)
      { 'quiet' => true }
    end

    # The selected property lines, whose corners can be numbered. Lots have none.
    def numbered_lines
      Builder.chosen.select { |e| Looks.line?(e) && Builder.lot_data(e).nil? }
    end

    def require_numbered
      Builder.step_out
      found = numbered_lines
      found.empty? ? raise(ArgumentError, 'Select a property line first') : found
    end

    def pick_corner(_p)
      lines = require_numbered.select { |g| g.get_attribute(Builder::DICT, 'closed') }
      raise ArgumentError, 'An open line starts at one of its ends. Use Reverse direction.' if lines.empty?
      Tools.choose(Tools::PickCorner.new(lines) { |line, i| start_at(line, i) })
      { 'quiet' => true }
    end

    # Makes corner number i (from 0) corner 1.
    def start_at(line, i)
      Builder.operation('Set Corner 1') { Builder.renumber(line) { |points, bulges| [points.rotate(i), bulges.rotate(i)] } }
    end

    def reverse_corners(_p)
      lines = require_numbered
      Builder.operation('Reverse Corners') do
        lines.each do |line|
          closed = line.get_attribute(Builder::DICT, 'closed')
          Builder.renumber(line) { |points, bulges| Builder.reversed(points, bulges, closed) }
        end
      end
      { 'message' => 'Direction reversed. The bearings now run the other way.' }
    end

    def reset_corners(_p)
      lines = require_numbered.select { |g| g.get_attribute(Builder::DICT, 'numbered_first') }
      raise ArgumentError, 'The corners still have their first numbering' if lines.empty?
      Builder.operation('Reset Corners') do
        lines.each do |line|
          data = JSON.parse(line.get_attribute(Builder::DICT, 'numbered_first'))
          Builder.renumber(line, data['points'], data['bulges'])
        end
      end
      { 'message' => 'The first numbering is back.' }
    end

    def load_courses(p)
      data = Readers.boundary_from_csv(Readers.read_text(require_file(p)))
      if data['kind'] == 'coords'
        courses = Readers.courses_of(data['points'])
        return { 'courses' => courses, 'start' => data['points'][0].map { |v| format('%.4f', v) },
                 'message' => "Loaded #{data['points'].size} corners as #{courses.size} courses. The start point was filled in under More options." }
      end
      note = data['skipped'] > 0 ? " #{data['skipped']} row(s) without a bearing were left out." : ''
      { 'courses' => data['courses'], 'message' => "Loaded #{data['courses'].size} courses.#{note}" }
    end

    MAX_RELIEF = 1000.0 # metres; a DXF with more height difference is misread

    def topo_points(p)
      factor = SurveyMath.unit_factor(p['units'])
      note = ''
      case p['source']
      when 'csv'
        r = Readers.points_from_csv(Readers.read_text(require_file(p)), p['format'] || 'auto')
        note = "Columns read as: #{r['format']}. Rows skipped: #{r['skipped']}."
        pts = r['points'].map { |q| q.map { |v| v * factor } }
      when 'dxf'
        text = Readers.read_text(require_file(p))
        entities = Readers.filter_layer(Readers.dxf_entities(text), p['layer'])
        links = Readers.xref_note(text)
        pts = entities.flat_map { |e| e['points'] }
        pts = pts.reject { |q| q[2].abs < 1e-9 } if p['skip_flat'] != false
        raise ArgumentError, ['No points with elevation found in the DXF.', links].compact.join("\n\n") if pts.empty?
        pts = pts.map { |q| q.map { |v| v * factor } }
        low, high = pts.map { |q| q[2] }.minmax
        if high - low > MAX_RELIEF
          raise ArgumentError, [
            format('The heights in this DXF run from %.2f to %.2f m, so some of it is not ground. ' \
                   'Heights by layer:', low, high) + "\n" + Readers.heights_by_layer(entities, factor),
            'Check the units, or type the layer that holds the survey under "Layer name contains".', links
          ].compact.join("\n\n")
        end
        note = ["Read #{pts.size} points from the DXF.", Readers.skipped_note(entities), links].compact.join("\n")
      when 'selection'
        pts = Builder.points_from_selection(p['skip_flat'] != false)
        note = "Read #{pts.size} points from the selection."
      when 'points'
        pts = Builder.points_from_selection(false, true)
        note = "Used #{pts.size} guide points."
      else
        raise ArgumentError, 'Choose a source'
      end
      [pts, note]
    end

    def create_topo(p)
      options = { 'thickness' => p['thickness'], 'contour_interval' => p['contour_interval'],
                  'major_every' => p['major_every'], 'name' => p['name'],
                  'in_place' => %w[selection points draw].include?(p['source']) }
      options = Contours.options(options.merge('main_interval' => p['main_interval'])) if p.key?('main_interval')
      if p['source'] == 'draw'
        Tools.choose(Tools::PlacePoints.new(options))
        return { 'quiet' => true }
      end
      boundary = nil
      if p['clip']
        boundary = Builder.boundary_from_selection
        raise ArgumentError, 'Select a closed property line (or a face) to clip to' unless boundary
      end
      pts, note = topo_points(p)
      level = ask_detail(pts.size)
      return { 'message' => 'Nothing was created.' } unless level
      Sketchup.status_text = "Choosing from #{pts.size} points..." if Detail::POINTS[level] && pts.size > Detail::POINTS[level]
      pts, less = Detail.reduce(pts, boundary, level)
      Sketchup.status_text = "Building ground from #{pts.size} points. Please wait..."
      line = p['clip'] && Sketchup.active_model.selection.find { |e| Looks.line?(e) || Builder.subdivision_box(e) }
      info = Builder.operation('Create Toposolid') do
        made = Builder.toposolid(pts, boundary, options.merge('reduced' => less))
        Follow.link(made['group'], line) if line
        made
      end
      model = Sketchup.active_model
      model.selection.clear
      model.selection.add(info['group'])
      model.active_view.zoom(info['group'])
      solid = Builder.solid?(info['group'])
      { 'message' => [
        'Toposolid created.', note, Detail.note(less),
        "Surface points: #{info['points']}, triangles: #{info['triangles']}",
        "Elevation: #{format('%.3f', info['min_z'])} to #{format('%.3f', info['max_z'])} m",
        "Solid: #{solid ? 'yes (watertight)' : 'no (check the boundary for crossing lines)'}",
        Builder.far_note(info['group'])
      ].compact.join("\n") }
    end

    # The detail for ground of this many points, or nil to stop. Asks when it will
    # take long, and offers less.
    def ask_detail(points)
      level = Detail.level_for(points)
      used = ->(l) { [points, Detail::POINTS[l] || points].min }
      return level if Detail.seconds(used.call(level)) < Detail::LONG
      # Only worth offering if it saves about half the time.
      offers = %w[medium light].select { |l| used.call(l) < used.call(level) * 0.6 }
      less = offers.find { |l| Detail.seconds(used.call(l)) < Detail::LONG } || offers.last
      text = "This ground has #{points} points and takes about #{time_text(Detail.seconds(used.call(level)))} on this computer. " \
             'SketchUp does not respond until it is done.'
      unless less
        return UI.messagebox("#{text}\n\nGo on?", MB_OKCANCEL) == IDOK ? level : nil
      end
      text += "\n\nMake a lighter one instead? It uses the #{used.call(less)} points that matter most and takes about " \
              "#{time_text(Detail.seconds(used.call(less)))}.\n\nYes: the lighter one\nNo: this one, and wait\nCancel: stop"
      { IDYES => less, IDNO => level }[UI.messagebox(text, MB_YESNOCANCEL)]
    end

    def time_text(seconds)
      return "#{[(seconds / 10.0).round, 1].max * 10} seconds" if seconds < 90
      "#{(seconds / 60.0).round} minutes"
    end

    # How much detail new ground gets on this computer.
    def set_detail(p)
      Detail.choose(p['level'].to_s)
      { 'quiet' => true, 'context' => context }
    end

    # --- drawing and shaping toposolids --------------------------------------------

    def sketch_settings(p)
      sides = SurveyMath.field(p['sides'], 'Sides', 6).to_i
      raise ArgumentError, 'Sides must be 3 to 100' unless sides.between?(3, 100)
      { 'sides' => sides, 'across' => p['across'], 'radius' => SurveyMath.field(p['radius'], 'Radius') }
    end

    # Starts drawing, or changes the shape of what is being drawn.
    def sketch_shape(p)
      purpose = p['purpose']
      settings = sketch_settings(p)
      tool = Tools::SketchTool.active
      if tool && tool.purpose == purpose
        tool.change_shape(p['shape'], settings)
      else
        group = purpose == 'new' ? nil : require_target(p)
        tool = Tools::SketchTool.new(purpose, p['shape'], settings, group)
        Tools.choose(tool)
      end
      tool.height = Builder.height_of(SurveyMath.field(p['elevation'], 'Elevation', Builder.origin_z)) if purpose == 'new'
      { 'quiet' => true }
    end

    def sketching
      Tools::SketchTool.active || raise(ArgumentError, 'Choose a shape and draw first')
    end

    def sketch_edit(p)
      tool = sketching
      case p['do']
      when 'undo' then tool.sketch.undo
      when 'clear' then tool.sketch.clear
      when 'close' then tool.sketch.close
      end
      tool.tell
      Sketchup.active_model.active_view.invalidate
      { 'quiet' => true }
    end

    # Makes the toposolid, crease or contour that was drawn.
    def sketch_finish(p)
      tool = sketching
      tool.sketch.finish_curve
      tool.purpose == 'new' ? create_drawn(tool, p) : draw_crease(tool, p)
    end

    def create_drawn(tool, p)
      sketch = tool.sketch
      raise ArgumentError, 'Draw an outline first' if sketch.empty?
      sketch.close unless sketch.closed
      raise ArgumentError, 'The outline crosses itself where it is marked red' unless sketch.crossings.empty?
      level = SurveyMath.field(p['elevation'], 'Elevation')
      height = level ? ->(_x, _y) { Builder.height_of(level) / Builder::M } : source_height(tool.source)
      group = Builder.operation('Draw Toposolid') do
        made = Builder.drawn_toposolid(sketch.points, sketch.bulges, Contours.options(p), &height)
        Follow.link(made, tool.linked_line) if tool.linked_line
        made
      end
      Tools.choose(nil)
      select_only([group])
      data = Builder.topo_data(group)
      area = data['triangles'].inject(0.0) { |s, t| s + Earth.plan_area(*t.map { |i| data['points'][i] }) }
      { 'message' => format('Toposolid created: %.2f sq.m, %.2f m thick.', area, data['thickness']), 'drawn' => true }
    end

    # Heights of a picked face or property line; otherwise height 0 of the model.
    def source_height(source)
      return ->(_x, _y) { 0.0 } unless source
      points = source[0].map { |q| [q.x.to_f / Builder::M, q.y.to_f / Builder::M, q.z.to_f / Builder::M] }
      a = points[0]
      best = points.combination(2).max_by { |b, c| Earth.plan_area(a, b, c).abs }
      return ->(_x, _y) { a[2] } if best.nil? || Earth.plan_area(a, *best).abs < 1e-6
      plane = Earth.plane(a, *best)
      ->(x, y) { Earth.height(plane, [x, y]) }
    end

    def draw_crease(tool, p)
      sketch = tool.sketch
      raise ArgumentError, 'Draw a line first' if sketch.points.size < 2
      group = tool.group
      path = SurveyMath.outline(sketch.points, sketch.bulges, sketch.closed)
      height = crease_height(group, p, tool.purpose)
      change_ground(group, tool.purpose == 'contour' ? 'Draw Contour' : 'Draw Split Line') do |data|
        made = TopoEdit.add_path(data, path, sketch.closed, &height)
        sketch.closed && p['inside'] == true ? TopoEdit.set_inside(made, path, &height) : made
      end
      sketch.clear
      tool.tell
      { 'quiet' => true }
    end

    # From an elevation to a height in the ground's own metres.
    def level_in(group, level)
      level - Builder.elevation_of(ORIGIN.transform(group.transformation).z)
    end

    def crease_height(group, p, purpose)
      if purpose == 'contour' || p['by'] == 'level'
        level = SurveyMath.field(p['level'], 'Elevation') || raise(ArgumentError, 'Enter the elevation of the line first')
        z = level_in(group, level)
        return ->(_x, _y, _now) { z }
      end
      offset = SurveyMath.field(p['offset'], 'Offset', 0.0)
      ->(_x, _y, now) { now + offset }
    end

    # Changes the ground in one step.
    def change_ground(group, title)
      Builder.operation(title) { Builder.render_topo(group, yield(Builder.topo_data(group))) }
      { 'quiet' => true }
    end

    def slope_ground(p)
      group = require_target(p)
      low = SurveyMath.field(p['start'], 'Start elevation') || raise(ArgumentError, 'Enter the start elevation')
      high = SurveyMath.field(p['end'], 'End elevation')
      percent = SurveyMath.field(p['percent'], 'Slope')
      raise ArgumentError, 'Enter the end elevation or the slope' if high.nil? && percent.nil?
      tool = Tools::SlopeArrow.new(group) do |a, b|
        top = high || low + SurveyMath.distance(a, b) * percent / 100.0
        change_ground(group, 'Slope Ground') { |data| TopoEdit.slope(data, a, b, level_in(group, low), level_in(group, top), p['tilt'] == true) }
      end
      Tools.choose(tool)
      { 'quiet' => true }
    end

    def support_ground(p)
      group = require_target(p)
      offset = SurveyMath.field(p['offset'], 'Offset', 0.0)
      tool = Tools::PickSupport.new(group) do |points, face|
        change_ground(group, 'Meet Support') { |data| meet_support(data, points, face, offset) }
      end
      Tools.choose(tool)
      { 'quiet' => true }
    end

    # Brings the ground to picked points, less the offset, along the edge or all
    # over the face.
    def meet_support(data, points, face, offset)
      if face
        a = points[0]
        best = points.combination(2).max_by { |b, c| Earth.plan_area(a, b, c).abs }
        raise ArgumentError, 'That face is upright. Click a level or sloping one, or an edge.' if Earth.plan_area(a, *best).abs < 1e-4
        plane = Earth.plane(a, *best)
        height = ->(x, y, _now) { Earth.height(plane, [x, y]) - offset }
        path = points.map { |q| q[0, 2] }
        return TopoEdit.set_inside(TopoEdit.add_path(data, path, true, &height), path, &height)
      end
      a, b = points
      length = SurveyMath.distance(a, b)
      raise ArgumentError, 'That edge is upright' if length < 0.01
      TopoEdit.add_path(data, [a[0, 2], b[0, 2]]) do |x, y, _now|
        t = ((x - a[0]) * (b[0] - a[0]) + (y - a[1]) * (b[1] - a[1])) / (length * length)
        a[2] + (b[2] - a[2]) * t - offset
      end
    end

    def edit_outline(p)
      Tools.choose(Tools::EditOutline.new(require_target(p)))
      { 'quiet' => true }
    end

    # --- how lines, text and contours look ------------------------------------------

    # Everything the panel behind the gear shows.
    def looks_get(_p = nil)
      { 'quiet' => true,
        'styles' => Looks::PARTS.map { |part| [part, Looks.styles(part)] }.to_h,
        'styles_used' => Looks::PARTS.map { |part| [part, Looks.in_use(part)] }.to_h,
        'styles_count' => Looks::PARTS.map { |part| [part, Looks.counts(part)] }.to_h,
        'picked' => Looks::PARTS.map { |part| [part, picked_style(part)] }.to_h,
        'look_types' => Looks.types, 'look_tags' => Looks.tags, 'look_colors' => Looks.colors_shown?, 'text_fonts' => Labels.fonts?,
        'drawing_scale' => Looks.drawing_scale, 'scale_set' => Looks.scale_set?,
        'model_colors' => Looks.model_colors }
    end

    # What the selected lines or contours look like: how many use which style, the
    # settings of the first, and what one has different from its style. nil without any.
    def picked_style(part)
      found = Looks.targets(part, 'selected')
      return if found.empty?
      looks = found.map { |g| Looks.of(g) }
      names = looks.map { |l| l["#{part}_style"] }
      known = Looks.styles(part)
      name = known.key?(names[0]) ? names[0] : nil
      own = looks.zip(names).flat_map do |look, n|
        known.key?(n) ? known[n].reject { |k, v| k == 'caption' || k == 'lot_corners' || look[k].to_s == v.to_s }.keys : []
      end
      { 'count' => found.size, 'names' => names.map { |n| known.key?(n) ? n : nil }.uniq, 'name' => name, 'own' => own.uniq,
        'look' => looks[0].select { |k, _| Looks.keys_of(part).include?(k) } }
    end

    def style_part(p)
      p['part'] == 'contours' ? 'contours' : 'lines'
    end

    def known_style(p)
      name = p['name'].to_s
      raise ArgumentError, "There is no style called \"#{name}\"" unless Looks.styles(style_part(p)).key?(name)
      name
    end

    # but: a name that may be taken in another case, because it is being changed.
    def free_style(p, but = nil)
      name = Looks.style_name(p['new_name'])
      taken = Looks.styles(style_part(p)).keys.any? { |n| n.casecmp(name).zero? && n != but }
      raise ArgumentError, "There already is a style called \"#{name}\"" if taken || name == but
      name
    end

    def style_values(p)
      keys = Looks.keys_of(style_part(p))
      Looks.clean((p['look'] || {}).select { |k, _| keys.include?(k) }).select { |k, _| keys.include?(k) }
    end

    def style_done(message, name)
      looks_get.merge('quiet' => false, 'message' => message, 'style_shown' => name)
    end

    # Stores a list of styles, here and for other models.
    def keep_styles(part, list)
      Looks.keep(part, list)
      Looks.keep_on_computer(part, list)
    end

    # Changes a style, and with it every line that uses it.
    def looks_save(p)
      part = style_part(p)
      name = known_style(p)
      values = style_values(p)
      Tools.choose(nil)
      used = Looks.users(part, name)
      picked = selected_contours
      Builder.operation('Save Survey Style') do
        settle_scale(p, values)
        keep_styles(part, Looks.styles(part).merge(name => values))
        used.each do |g|
          own = Looks.of(g)['own']
          # A height that was typed for one line, in metres, ends with this kind of text.
          own = own.reject { |k, _| %w[text_height text_style].include?(k) } if own && values['text_style'] == 'paper'
          restyle(part, g, values, name, own)
        end
        select_again(picked)
      end
      style_done("Style \"#{name}\" saved. #{used.size} updated in the model.#{type_note(values)}", name)
    end

    # A new style with the values shown. give: the selected lines get it.
    # use: new ones get it too.
    def looks_duplicate(p)
      part = style_part(p)
      name = free_style(p)
      values = style_values(p)
      found = p['give'] == true ? Looks.targets(part, 'selected') : []
      Tools.choose(nil) unless found.empty?
      picked = selected_contours
      Builder.operation('New Survey Style') do
        keep_styles(part, Looks.styles(part).merge(name => values))
        Looks.use(part, name) if p['use'] == true
        settle_scale(p, values) unless found.empty?
        (found + (part == 'lines' ? hidden_parcels(found) : [])).each { |g| restyle(part, g, values, name) }
        select_again(picked) unless found.empty?
      end
      gets = [("the #{found.size} selected" unless found.empty?), ('new ones' if p['use'] == true)].compact
      style_done("Style \"#{name}\" made.#{" It is used for #{gets.join(' and ')}." unless gets.empty?}", name)
    end

    def looks_rename(p)
      part = style_part(p)
      old = known_style(p)
      raise ArgumentError, 'The Standard style keeps its name. Duplicate it instead.' if old == Looks::STANDARD
      name = free_style(p, old)
      Builder.operation('Rename Survey Style') do
        used = Looks.in_use(part) == old
        members = Looks.users(part, old)
        keep_styles(part, Looks.styles(part).map { |n, v| [n == old ? name : n, v] }.to_h)
        Looks.use(part, name) if used
        members.each { |g| Looks.store(g, Looks.of(g).merge("#{part}_style" => name)) }
      end
      style_done("Renamed to \"#{name}\".", name)
    end

    # Lines that use it keep how they look.
    def looks_delete(p)
      part = style_part(p)
      name = known_style(p)
      raise ArgumentError, 'The Standard style cannot be deleted' if name == Looks::STANDARD
      Builder.operation('Delete Survey Style') do
        Looks.users(part, name).each { |g| Looks.store(g, Looks.of(g).merge("#{part}_style" => nil)) }
        keep_styles(part, Looks.styles(part).reject { |n, _| n == name })
      end
      style_done("Style \"#{name}\" deleted. Lines that used it stay as they are.", Looks.in_use(part)).merge('style_fresh' => true)
    end

    # For lines and contours made from now on.
    def looks_use(p)
      name = known_style(p)
      if style_values(p) != Looks.styles(style_part(p))[name]
        raise ArgumentError, 'Save the style first, so that new ones get what is shown'
      end
      Builder.operation('Choose Survey Style') { Looks.use(style_part(p), name) }
      style_done("New ones in this model get the style \"#{name}\".", name)
    end

    # The list of styles beside the lines themselves: for what is selected, or for new ones.
    def give_style(p)
      name = known_style(p)
      if p['new'] == true
        Builder.operation('Choose Survey Style') { Looks.use('lines', name) }
        return { 'quiet' => true, 'context' => context }
      end
      done = looks_apply('part' => 'lines', 'name' => name, 'scope' => 'selected', 'look' => Looks.styles('lines')[name], 'known' => true)
      { 'message' => done['message'], 'context' => context }
    end

    # What that list shows. now: styles of what is selected; nil for settings that are no style.
    def style_state
      known = Looks.styles('lines').keys
      now = Looks.targets('lines', 'selected').map { |g| Looks.of(g)['lines_style'] }.uniq
      { 'names' => known, 'used' => Looks.in_use('lines'), 'now' => now.map { |n| known.include?(n) ? n : nil }.uniq }
    end

    # Gives lines the values shown. They belong to the style if those are its own.
    def looks_apply(p)
      part = style_part(p)
      found = Looks.targets(part, p['scope'], p['scope_tag'])
      if found.empty?
        what = part == 'contours' ? 'contours or toposolid' : 'property lines or lots'
        raise ArgumentError, p['scope'] == 'selected' ? "Select #{what} in the model first" : "There are no #{what} there"
      end
      values = style_values(p)
      hidden = part == 'lines' ? hidden_parcels(found) : []
      found += hidden
      name = p['name'].to_s
      name = nil unless p['known'] || Looks.styles(part)[name] == values
      Tools.choose(nil)
      picked = selected_contours
      Builder.operation('Change Survey Style') do
        settle_scale(p, values)
        found.each { |g| restyle(part, g, values, name) }
        select_again(picked)
      end
      found -= hidden
      note = name ? "Style \"#{name}\" given to" : 'Changed'
      style_done("#{note} #{found.size} #{part == 'contours' ? 'contour group(s)' : 'line(s) or lot(s)'}.#{type_note(values)}#{Contours.note(contours_now) if part == 'contours'}", p['name'])
    end

    # The undivided line of lots that all get a style gets it too, for when it comes back.
    def hidden_parcels(lots)
      boxes = lots.select { |g| Builder.lot_data(g) }.map { |g| Builder.around(g) }.compact.uniq.select { |g| Builder.subdivision_box(g) }
      whole = boxes.select { |box| (Builder.lots_in(box) - lots).empty? }
      whole.map { |box| Builder.parcel_line(JSON.parse(box.get_attribute(Builder::DICT, 'plan'))) }.compact.select { |g| g.hidden? && Looks.line?(g) } - lots
    end

    # own: settings that this line has for itself. Without them it gets all of the style;
    # what a lot shows in its middle is not part of a style.
    def restyle(part, group, values, name, own = nil)
      own ||= (Looks.of(group)['own'] || {}).select { |k, _| %w[caption lot_corners].include?(k) } if part == 'lines' && Builder.lot_data(group)
      look = Looks.of(group).merge(values).merge("#{part}_style" => name)
      return Looks.restyle_contours(group, look) if part == 'contours'
      Looks.redraw_line(group, look.merge(own || {}).merge('own' => own || {}))
    end

    def contours_now
      Sketchup.active_model.active_entities.grep(Sketchup::Group).select { |g| g.get_attribute(Builder::DICT, 'owner_pid') }
    end

    # The toposolid that contours belong to.
    def ground_of(contours)
      ground = Sketchup.active_model.find_entity_by_persistent_id(contours.get_attribute(Builder::DICT, 'owner_pid'))
      ground if ground && ground.valid? && ground.get_attribute(Builder::DICT, 'topo')
    end

    # Grounds whose contours are selected. Drawing them again makes new ones.
    def selected_contours
      Builder.selected.grep(Sketchup::Group).select { |g| g.get_attribute(Builder::DICT, 'owner_pid') }.map { |g| ground_of(g) }.compact
    end

    def select_again(grounds)
      Sketchup.active_model.selection.add(grounds.map { |g| Builder.contours_of(g) }.compact) unless grounds.empty?
    end

    # The selected grounds, or those of selected contours.
    def grounds_picked
      own = Builder.selected.grep(Sketchup::Group).select { |g| g.get_attribute(Builder::DICT, 'topo') }
      (own + selected_contours).uniq
    end

    # Spacing of sub and main contours, in metres, for what is selected.
    def set_contours(p)
      Builder.step_out
      grounds = grounds_picked
      raise ArgumentError, 'Select the ground or its contours first' if grounds.empty?
      interval, every = Contours.spacing(p['sub'], p['main'])
      picked = selected_contours
      Builder.operation('Contour Spacing') do
        grounds.each do |g|
          data = Builder.topo_data(g).merge('contour_interval' => interval, 'major_every' => every)
          g.set_attribute(Builder::DICT, 'topo', JSON.generate(data))
          Builder.redraw_contours(g, data)
        end
        select_again(picked)
      end
      { 'message' => told_contours(grounds, interval, every), 'context' => context }
    end

    def told_contours(grounds, interval, every)
      return 'Contours are off. Type a spacing to show them again.' if interval <= 0
      lines = grounds.map { |g| Builder.contours_of(g) }.compact.flat_map { |c| c.entities.grep(Sketchup::Group) }
      main = lines.count { |l| l.get_attribute(Builder::DICT, 'main') }
      return "No contours: this ground is flat, or it has no level at a multiple of #{SurveyMath.plain(interval)} m." if lines.empty?
      kinds = [["#{main} main", interval * every], ["#{lines.size - main} sub", every == 1 ? 0 : interval]].select { |_, step| step > 0 }
      "Contours: #{kinds.map { |name, step| "#{name}, every #{SurveyMath.plain(step.round(6))} m" }.join('; ')}.#{Contours.note(grounds.map { |g| Builder.contours_of(g) })}"
    end

    # [sub, main] of what is selected, or nil.
    def spacing_state(topo, data)
      return Contours.spacing_of(data) if topo
      found = Builder.selected.grep(Sketchup::Group).find { |g| g.get_attribute(Builder::DICT, 'owner_pid') }
      return nil unless found && ground_of(found)
      text = found.get_attribute(Builder::DICT, 'spacing')
      text ? JSON.parse(text) : Contours.spacing_of(Builder.topo_data(ground_of(found)))
    end

    def match_color(_p)
      Tools.choose(Tools::MatchColor.new)
      { 'quiet' => true }
    end

    def looks_colors(p)
      on = p['on'] != false
      Looks.show_colors(on)
      return looks_get(p).merge('quiet' => false, 'message' => 'All edges of the model have one colour again. Line colours are kept, but do not show.') unless on
      edges, objects = Looks.painted_others
      parts = []
      parts << "#{objects} painted group(s) or component(s)" if objects > 0
      parts << "#{edges} painted edge(s)" if edges > 0
      message = 'Line colours show now. This setting is for all edges of the model'
      message += parts.empty? ? ', but nothing else has painted edges.' : ": the edges of #{parts.join(' and ')} that are not from this extension show their colour too."
      message += ' Scenes keep the setting they were saved with: update a scene to keep the colours there.' if Sketchup.active_model.pages.size > 0
      looks_get(p).merge('quiet' => false, 'message' => message, 'warn' => !parts.empty?)
    end

    # The drawing scale that fits the view, set at once.
    def scale_from_view(p)
      scale, shown = Looks.scale_of_view(Sketchup.active_model.active_view)
      done = set_scale(p.merge('scale' => scale))
      done.merge('message' => "This view shows the model at about 1:#{shown.round}. #{done['message']}")
    end

    # The drawing scale of the model: of everything but the scenes with their own.
    def set_scale(p)
      scale = Scales.read(p['scale'], 'Drawing scale')
      change_scales(scale, {})
    end

    # Scales of scenes: 'base' that of the model, 'scenes' [{ name, scale }], blank for
    # that of the model. 'paper': write all texts in mm on paper from now on.
    def set_scales(p)
      base = Scales.read(p['base'], 'Scale of the model')
      pages = Sketchup.active_model.pages
      own = (p['scenes'] || []).each_with_object({}) do |s, all|
        page = pages.find { |q| q.name == s['name'] }
        raise ArgumentError, "The scene \"#{s['name']}\" is gone or has another name now. Open this page again." unless page
        all[page] = s['scale'].to_s.strip.empty? ? nil : Scales.read(s['scale'], "Scene \"#{s['name']}\"")
      end
      change_scales(base, own, p['paper'] == true)
    end

    # One scene, which is made when there is none with that name.
    def set_scene_scale(p)
      scale = Scales.read(p['scale'], 'Drawing scale')
      pages = Sketchup.active_model.pages
      page = pages.find { |q| q.name == p['name'] }
      # The first scale of a model is also that of the model, so there is one set.
      base = Looks.scale_set? ? Looks.base_scale : scale
      done = change_scales(base, {}, p['paper'] == true) do |own|
        page ||= pages.add(p['name'])
        own[page] = scale
      end
      # Afterwards, so that the scene is shown as it is now.
      pages.selected_page = page unless pages.selected_page == page
      done
    end

    def change_scales(base, own, paper = false)
      Tools.choose(nil)
      picked = selected_contours
      parts = nil
      Builder.operation('Drawing Scale') do
        yield(own) if block_given?
        texts_on_paper if paper
        parts = Scales.set(base, own)
        select_again(picked)
      end
      { 'drawing_scale' => base, 'scale_set' => true, 'message' => told_scales(base, parts), 'context' => context, 'fixed_texts' => fixed_texts.size }
    end

    # For the page with the scales.
    def scales_page(_p)
      { 'quiet' => true, 'drawing_scale' => Looks.base_scale, 'fixed_texts' => fixed_texts.size, 'context' => context }
    end

    def told_scales(base, parts)
      list = Scales.sets
      told = list.empty? ? "Drawing scale 1:#{SurveyMath.plain(base)}#{', for all scenes' if Sketchup.active_model.pages.size > 1}." : "Drawing scales: #{list.map { |s| "1:#{SurveyMath.plain(s)}" }.join(', ')}. Each scene shows the texts of its own."
      lines, grounds, labels = parts
      return "#{told} Texts in mm on paper will use it." if parts.all?(&:zero?)
      made = [[lines, 'line(s) or lot(s)'], [grounds, 'ground(s) with thick contours'], [labels, 'label(s)']].select { |n, _| n > 0 }
      "#{told} Changed #{made.map { |n, name| "#{n} #{name}" }.join(', ')}."
    end

    # Lines whose texts are the same at every scale.
    def fixed_texts
      Looks.targets('lines', 'all').reject { |g| (look = Looks.of(g))['text'] == false || look['text_style'] == 'paper' }
    end

    # All styles and lines from now on in mm on paper. Within an operation.
    def texts_on_paper
      paper = lambda do |look|
        own = (look['own'] || {}).reject { |k, _| %w[text_style text_height].include?(k) }
        name = %w[auto flat].include?(look['name_style']) ? 'paper' : look['name_style']
        look.merge('text_style' => 'paper', 'name_style' => name).merge(look.key?('own') ? { 'own' => own } : {})
      end
      lines = fixed_texts
      Looks.keep('lines', Looks.styles('lines').map { |name, look| [name, paper.call(look)] }.to_h)
      lines.each { |g| Looks.store(g, paper.call(Looks.of(g))) }
    end

    # Texts in mm on paper need a scale; the one that was shown is used from now on.
    def settle_scale(p, look)
      return if Looks.scale_set? || !(Looks.on_paper?(look) || Contours.wide?(look))
      typed = SurveyMath.field(p['scale'], 'Drawing scale', 0.0)
      Looks.drawing_scale = typed > 0 ? typed : Looks.drawing_scale(look)
    end

    # What to add to the outcome when a line type could not be used.
    def type_note(values)
      tags = Looks.refused_types(values)
      return '' if tags.empty?
      " The line type was not changed: other objects are on the tag \"#{tags.join('", "')}\" as well, and would get it too. Choose a tag of its own."
    end

    def help(p)
      Dialog.help(p['topic'])
      { 'quiet' => true }
    end

    def about(_p)
      { 'message' => about_text }
    end

    def about_text
      doctor = Voids.doctor? ? 'found' : 'not installed'
      waiting = Update.waiting
      ["Site Survey Tools #{VERSION}", 'by JNR Site Survey Tools', *(waiting && "Version #{waiting} is installed. Restart SketchUp to use it."), '',
       "SketchUp #{Sketchup.version}", "Ruby #{RUBY_VERSION}", "Solid Doctor: #{doctor}"].join("\n")
    end

    # --- cutting with voids -------------------------------------------------------

    # The toposolid being cut: the selected one, else the one the dialog last
    # used, else the only one there is.
    def cut_target(p)
      here = Sketchup.active_model.active_entities.grep(Sketchup::Group)
                     .select { |g| g.get_attribute(Builder::DICT, 'kind') == 'toposolid' }
      Builder.selected_toposolid || here.find { |g| g.persistent_id == p['target'].to_i } || (here.size == 1 ? here[0] : nil)
    end

    def require_target(p)
      cut_target(p) || raise(ArgumentError, 'Select the toposolid to cut first')
    end

    # Everything the Cut panel shows about a toposolid.
    def cut_state(group)
      data = Builder.topo_data(group)
      rows = (data['voids'] || []).map do |v|
        entity = Voids.find(v['pid'])
        v.merge('changed' => Voids.changed?(group, v), 'marked' => entity ? Voids.marked?(entity) : false)
      end
      # Cut with version 2.1.0: its volumes were worked out in another way.
      old = !rows.empty? && !data.key?('totals')
      rows = rows.map { |r| Voids.settings_of(r).merge('changed' => true, 'dug' => r['cut'].to_f, 'stays' => 0.0, 'overcut' => 0.0) } if old
      state = { 'target' => group.persistent_id, 'name' => group.name, 'voids' => rows, 'totals' => data['totals'],
                'unlisted' => Voids.unlisted(group, data),
                'reduced' => Detail.note(data['reduced']),
                'show' => data['show'] || 'dug', 'swell' => data['swell'].to_f, 'doctor' => Voids.doctor? }
      original = data['original']
      return state if original.nil? || original['points'] == data['points']
      cut, fill = earth_moved(data)
      state.merge('shape_cut' => cut, 'shape_fill' => fill)
    end

    # Cut and fill of reshaping the ground, worked out once for each shape.
    def earth_moved(data)
      key = [data['points'], data['original']['points']].hash
      return @earth_moved[1] if @earth_moved && @earth_moved[0] == key
      result = Earth.between(data['original']['points'], data['original']['triangles'], data['points'], data['triangles'])
      @earth_moved = [key, result]
      result
    end

    def cut_info(p)
      group = cut_target(p)
      { 'quiet' => true, 'cut' => group && cut_state(group) }
    end

    # Runs the block on the list of voids, then cuts the ground again.
    def change_voids(group, title)
      data = Builder.topo_data(group)
      Builder.operation(title) do
        rows = yield((data['voids'] || []).map(&:dup))
        rows.each { |r| Voids.tidy_mark(Voids.find(r['pid'])) }
        Builder.render_topo(group, data.merge('voids' => rows))
      end
      result = { 'cut' => cut_state(group) }
      note = void_problems(result['cut']['voids'])
      unless result['cut']['totals']
        note = [note, 'Too many solids overlap to work out the totals. The ground is still cut.'].compact.join("\n")
      end
      if rows_cut?(result['cut']) && !Builder.solid?(group)
        note = [note, 'The cut ground is not watertight, probably where several solids meet in one corner. ' \
                      'Join those solids into one, then press Update cuts. The volumes are still right.'].compact.join("\n")
      end
      note ? result.merge('message' => note, 'warn' => true) : result.merge('quiet' => true)
    end

    def rows_cut?(state)
      state['voids'].any? { |r| r['state'] == 'ok' }
    end

    # What is wrong with voids that do not cut, or nil.
    def void_problems(rows)
      lines = rows.map do |r|
        case r['state']
        when 'leaks'
          entity = Voids.find(r['pid'])
          why = entity && Voids.diagnose(entity)
          "#{r['name']} is not a closed solid#{why.to_s.empty? ? '' : " (#{why})"}, so it does not cut."
        when 'outside' then "#{r['name']} does not reach into this ground."
        when 'failed' then "#{r['name']} could not be cut out. Move it slightly, then press Update cuts."
        when 'missing' then "#{r['name'] || 'A void'} is no longer beside the toposolid in the model."
        end
      end.compact
      lines.empty? ? nil : lines.join("\n")
    end

    def add_voids(group, entities, settings = {})
      entities = entities.select { |e| Voids.candidate?(e) }
      raise ArgumentError, 'Select the footings, slabs or other solids to cut with first' if entities.empty?
      if entities.any? { |e| e.parent != group.parent }
        raise ArgumentError, 'The solid must be at the same level as the toposolid, not inside another group'
      end
      change_voids(group, 'Cut Toposolid') do |rows|
        entities.each do |e|
          next if rows.any? { |r| r['pid'] == e.persistent_id }
          rows << Voids::DEFAULTS.merge(settings).merge('pid' => e.persistent_id, 'name' => Voids.name_of(e))
        end
        rows
      end
    end

    def cut_add(p)
      add_voids(require_target(p), Sketchup.active_model.selection.to_a)
    end

    # Adds the solids that stand in the hole, as they stay in the ground.
    def cut_unlisted(p)
      group = require_target(p)
      found = Voids.unlisted(group, Builder.topo_data(group)).map { |r| Voids.find(r['pid']) }.compact
      raise ArgumentError, 'Everything that stands in the hole is in the list' if found.empty?
      add_voids(group, found)
    end

    def cut_copies(p)
      group = require_target(p)
      entity = Voids.find(p['pid']) || raise(ArgumentError, 'That solid is no longer in the model')
      copies = entity.definition.instances.select { |e| e.parent == group.parent }
      row = (Builder.topo_data(group)['voids'] || []).find { |r| r['pid'] == p['pid'] } || {}
      add_voids(group, copies, Voids.settings_of(row).select { |k, _| Voids::DEFAULTS.key?(k) })
    end

    def cut_pick(p)
      Tools.choose(Tools::PickSolids.new(require_target(p)))
      { 'quiet' => true }
    end

    def cut_draw(p)
      group = require_target(p)
      options = { 'shape' => p['shape'], 'sides' => SurveyMath.field(p['sides'], 'Sides', 6).to_i,
                  'depth' => SurveyMath.field(p['depth'], 'Depth'), 'level' => SurveyMath.field(p['level'], 'Bottom level') }
      raise ArgumentError, 'Sides must be 3 to 100' unless options['sides'].between?(3, 100)
      raise ArgumentError, 'Depth must be more than 0' if options['depth'] && options['depth'] <= 0
      Tools.choose(Tools::DrawVoid.new(group, options))
      { 'quiet' => true }
    end

    def cut_set(p)
      group = require_target(p)
      change = {}
      change['open'] = p['open'] == true if p.key?('open')
      { 'role' => Voids::ROLES, 'over_fill' => Voids::FILLS }.each do |k, allowed|
        next unless p.key?(k)
        raise ArgumentError, "Unknown choice: #{p[k]}" unless allowed.include?(p[k])
        change[k] = p[k]
      end
      change['keep_to'] = SurveyMath.field(p['keep_to'], 'Level') if p.key?('keep_to')
      { 'working' => 'Working space', 'slope' => 'Side slope',
        'over_side' => 'Overcut at the sides', 'over_under' => 'Overcut underneath' }.each do |k, label|
        next unless p.key?(k)
        change[k] = SurveyMath.field(p[k], label, 0.0)
        raise ArgumentError, "#{label} cannot be negative" if change[k] < 0
      end
      depth = SurveyMath.field(p['depth'], 'Depth')
      raise ArgumentError, 'Depth must be more than 0' if depth && depth <= 0
      change_voids(group, 'Change Void') do |rows|
        row = rows.find { |r| r['pid'] == p['pid'] } || raise(ArgumentError, 'That void is no longer in the list')
        if depth
          entity = Voids.find(row['pid']) || raise(ArgumentError, 'That solid is no longer in the model')
          Voids.deepen(entity, group, depth - row['depth'])
        end
        row.merge!(Voids.settings_of(row)).merge!(change)
        if p['all'] # the same settings for every solid in the list
          settings = Voids::DEFAULTS.keys.each_with_object({}) { |k, h| h[k] = row[k] }
          rows.each { |r| r.merge!(settings) }
        end
        rows
      end
    end

    # What the ground looks like: the open holes, or after backfilling.
    def cut_show(p)
      group = require_target(p)
      raise ArgumentError, "Unknown choice: #{p['show']}" unless %w[dug filled].include?(p['show'])
      set_cut_data(group, 'Show Ground', 'show' => p['show'])
      { 'quiet' => true, 'cut' => cut_state(group) }
    end

    # Dug soil is looser, so it takes up more room in a truck.
    def cut_swell(p)
      group = require_target(p)
      swell = SurveyMath.field(p['swell'], 'Swell', 0.0)
      raise ArgumentError, 'Swell must be 0 to 200 percent' unless swell.between?(0, 200)
      data = Builder.topo_data(group)
      Builder.operation('Set Swell') { group.set_attribute(Builder::DICT, 'topo', JSON.generate(data.merge('swell' => swell))) }
      { 'quiet' => true, 'cut' => cut_state(group) }
    end

    def set_cut_data(group, title, change)
      data = Builder.topo_data(group).merge(change)
      Builder.operation(title) { Builder.render_topo(group, data) }
    end

    def cut_remove(p)
      change_voids(require_target(p), 'Remove Void') { |rows| rows.reject { |r| r['pid'] == p['pid'] } }
    end

    def cut_update(p)
      result = change_voids(require_target(p), 'Update Cuts') { |rows| rows }
      result['warn'] ? result : result.merge('quiet' => false, 'message' => 'Cuts updated.')
    end

    # Turns a solid into a see-through void, or back.
    def cut_mark(p)
      entity = Voids.find(p['pid']) || raise(ArgumentError, 'That solid is no longer in the model')
      Builder.operation(p['marked'] ? 'Set as Void' : 'Set as Solid') { p['marked'] ? Voids.mark(entity) : Voids.unmark(entity) }
      cut_info(p)
    end

    def cut_select(p)
      entity = Voids.find(p['pid'])
      select_only([entity]) if entity
      { 'quiet' => true }
    end

    def open_doctor(p)
      raise ArgumentError, 'Solid Doctor is not installed' unless Voids.doctor?
      cut_select(p)
      ::JNR::SolidDoctor.open
      { 'quiet' => true }
    end

    def require_toposolid
      Builder.selected_toposolid || raise(ArgumentError, 'Select a toposolid first')
    end

    def edit_topo(p)
      group = Builder.selected_toposolid || cut_target(p) || require_toposolid
      Builder.topo_data(group) # fails early if it cannot be edited
      tool = Tools::EditPoints.new(group, p['mode'].to_s, *tool_settings(p))
      Tools.choose(tool)
      { 'quiet' => true, 'placing' => tool.placing.merge('text' => tool.placing_text) }
    end

    def tool_settings(p)
      [SurveyMath.number(p['radius']) || 0.0, SurveyMath.number(p['step']) || 0.05, p['labels'] != false]
    end

    def tool_options(p)
      tool = Tools::EditPoints.active
      return { 'quiet' => true } unless tool
      tool.configure(*tool_settings(p))
      tool.changed
      { 'quiet' => true }
    end

    # How high new points go, as chosen in the window.
    def set_placing(p)
      tool = edit_tool
      raise ArgumentError, "Unknown choice: #{p['by']}" unless %w[ground level].include?(p['by'])
      raise ArgumentError, "Unknown choice: #{p['base']}" unless %w[set zero own].include?(p['base'])
      tool.place_by('by' => p['by'], 'offset' => SurveyMath.field(p['offset'], 'Offset', 0.0), 'level' => SurveyMath.field(p['level'], 'Elevation'),
                    'base' => p['base'], 'own' => SurveyMath.field(p['own'], 'Measured from'))
      { 'quiet' => true, 'placing' => tool.placing.merge('text' => tool.placing_text) }
    end

    def edit_tool
      Tools::EditPoints.active || raise(ArgumentError, 'Press "Move" first, then click a point')
    end

    def optional_number(p, key, label)
      SurveyMath.field(p[key], label)
    end

    # The "Apply" button: exact values for the selected point or points.
    def apply_point(p)
      tool = edit_tool
      raise ArgumentError, 'Click a point in the model first' if tool.selected.empty?
      if tool.selected.size == 1
        tool.set_position(optional_number(p, 'e', 'Easting'), optional_number(p, 'n', 'Northing'), p['z'])
      else
        raise ArgumentError, 'Type an elevation' if p['z'].to_s.strip.empty?
        tool.apply_text(p['z'])
      end
      { 'message' => "Updated #{tool.selected.size} point(s)." }
    end

    def add_point(p)
      tool = edit_tool
      e = optional_number(p, 'e', 'Easting')
      n = optional_number(p, 'n', 'Northing')
      raise ArgumentError, 'Enter the Easting and Northing of the new point' unless e && n
      tool.add_at_coordinates(e, n, optional_number(p, 'z', 'Elevation'))
      { 'message' => 'Point added.' }
    end

    def reset_topo(p)
      group = cut_target(p) || require_toposolid
      data = TopoEdit.reset(Builder.topo_data(group))
      Builder.operation('Reset Topo Shape') do
        Builder.render_topo(group, data)
        Follow.again(group)
      end
      { 'message' => 'Shape reset to the original points.' }
    end

    # --- subdividing ---------------------------------------------------------------

    # What is there to slice: a subdivision, or a parcel that is not divided yet.
    # Only what is selected counts. { 'plan', 'sub', 'frame' (to the model) }
    def slicing
      Builder.step_out
      sub = Builder.subdivision
      return { 'plan' => sub['plan'], 'sub' => sub, 'frame' => sub['transformation'] } if sub
      parcel = Builder.parcel_from_selection
      { 'plan' => Builder.new_plan(parcel), 'sub' => nil, 'frame' => parcel['frame'], 'entity' => parcel['entity'] }
    end

    # Starts the mouse tool, or switches it. mode: 'slice' or 'change'.
    def slice_start(p)
      tool = Tools::Slicer.active
      if tool
        tool.set(p['mode'], p['all'] == true)
      else
        Tools.choose(Tools::Slicer.new(slicing, p['mode'], p['all'] == true))
      end
      { 'quiet' => true }
    end

    # Draws a changed plan in one step. Returns the subdivision as it is then.
    def save_plan(work, plan, title, names = {})
      Builder.leave_groups
      sub = work['sub']
      box = Builder.operation(title) do
        # Before anything is drawn: this can set the origin.
        Builder.ensure_origin([0.0, 0.0], true) unless sub
        entity = work['entity']
        made = Builder.draw_plan(plan, sub, names, entity && entity.parent.entities)
        Builder.follow_plan(plan) if sub && sub['plan']['points'] != plan['points']
        entity.hidden = true if entity && plan['options']['hide_original'] != false
        Follow.share(made, plan)
        made
      end
      select_box(box)
      Dialog.context_changed if Builder.selected.size == 1
      Builder.subdivision
    end

    # Selects a subdivision: its group, or the outermost one around it.
    def select_box(box)
      while (outer = Builder.around(box))
        box = outer
      end
      select_only([box])
    end

    def select_only(entities)
      Builder.select(entities)
    end

    def require_subdivision
      Builder.step_out
      Builder.subdivision || raise(ArgumentError, 'Select a subdivision first')
    end

    # A lot gets a name and an exact area. The line that cut it last moves, or the
    # one chosen in the model.
    def set_lot(p)
      sub = require_subdivision
      id = p['id'].to_i
      raise ArgumentError, 'That lot is no longer there' unless sub['lots'][id]
      plan = sub['plan']
      area = Units.read_area(p['area'])
      raise ArgumentError, "Area is not a number: #{p['area']}" if area.nil? && !p['area'].to_s.strip.empty?
      now = Slices.evaluate(plan)[0][id]['area']
      # The window shows two decimals; the same number is no change.
      if area && Units.area_number(now) != Units.area_number(area)
        line = Tools::Slicer.active && Tools::Slicer.active.line
        s = line && plan['slices'][line]
        line = nil unless s && [s['of'], s['new']].include?(id)
        plan = Slices.change_area(plan, id, area, line)
      end
      name = p['name'].to_s.strip
      names = name.empty? ? {} : { id => name }
      save_plan({ 'sub' => sub }, plan, 'Change Lot', names)
      Tools::Slicer.active.reload if Tools::Slicer.active
      { 'quiet' => true }
    end

    # Chooses the lots that share the remainder when another gets an area.
    def set_rest(p)
      sub = require_subdivision
      ids = (p['ids'] || []).map(&:to_i) & sub['lots'].keys
      raise ArgumentError, 'Leave at least one lot without a tick, to type its area' if ids.size == sub['lots'].size
      save_plan({ 'sub' => sub }, sub['plan'].merge('rest' => ids), 'Lots for the Remainder')
      Tools::Slicer.active.reload if Tools::Slicer.active
      { 'quiet' => true }
    end

    # Whether the ground under the lots is sliced with them, or stays in one piece.
    def set_ground(p)
      sub = require_subdivision
      on = p['on'] == true
      plan = sub['plan'].merge('options' => sub['plan']['options'].merge('ground' => on))
      box = nil
      Builder.leave_groups
      Builder.operation(on ? 'Slice Ground' : 'Keep Ground Whole') do
        box = Builder.draw_plan(plan, sub)
        on ? Follow.share(box, plan) : Follow.join(box)
      end
      select_box(box)
      Dialog.context_changed
      Tools::Slicer.active.reload if Tools::Slicer.active
      { 'quiet' => true }
    end

    # Starts asking who gets the land of a lot; without a number, which lot first.
    def ask_remove(p)
      sub = require_subdivision
      raise ArgumentError, 'This is the only lot. Use Remove Subdivision instead.' if Slices.numbers(sub['plan']).size < 2
      Tools.choose(Tools::RemoveLot.new(slicing, p['id'] && p['id'].to_i))
      { 'quiet' => true }
    end

    # Lots that were deleted by hand leave a hole. Asks the same for them.
    def ask_deleted(box, gone)
      Builder.step_out
      Builder.leave_groups
      select_box(box)
      work = slicing
      return unless work['sub'] && work['sub']['box'] == box
      tool = Tools::RemoveLot.new(work, gone[0], gone)
      Dialog.show('subdivide/slice')
      Tools.choose(tool)
    end

    def remove_choice(p)
      tool = Tools::RemoveLot.active || raise(ArgumentError, 'Choose the lot to remove first')
      tool.choose(p['key'].to_s)
      tool.changed
      { 'quiet' => true }
    end

    def remove_lot(_p)
      tool = Tools::RemoveLot.active || raise(ArgumentError, 'Choose the lot to remove first')
      done = tool.answer
      plan = done['plan']
      Tools.choose(nil)
      if Slices.whole?(plan) && done['others'].empty?
        clear_subdivision(done['work']['sub'], 'Remove Lot')
        return { 'message' => "One lot is left, so it is the undivided property line again.\nUndo brings the lots back." }
      end
      save_plan(done['work'], plan, 'Remove Lot', { without: done['others'] })
      { 'message' => done['message'] }
    end

    # A lot that was deleted by hand, or left out before, is there again.
    def put_lot_back(p)
      if p['id']
        sub = require_subdivision
        save_plan({ 'sub' => sub }, Slices.put_back(sub['plan'], p['id'].to_i), 'Put Lot Back')
      else
        tool = Tools::RemoveLot.active || raise(ArgumentError, 'That lot is back already')
        done = tool.put_back
        Tools.choose(nil)
        save_plan(done['work'], done['plan'], 'Put Lot Back', { without: done['others'] })
      end
      { 'message' => 'The lot is back.' }
    end

    # Removes the line chosen in the model.
    def remove_slice(_p)
      tool = Tools::Slicer.active
      raise ArgumentError, 'Click a line in the model first' unless tool && tool.line
      tool.remove_line
      { 'quiet' => true }
    end

    def slice_options(p)
      sub = require_subdivision
      plan = sub['plan'].merge('options' => sub['plan']['options'].merge('labels' => p['labels'] != false, 'hide_original' => p['hide_original'] != false).merge(p.key?('face') ? { 'face' => p['face'] == true } : {}))
      line = plan['original'] && Sketchup.active_model.find_entity_by_persistent_id(plan['original'])
      changed = plan['options'].select { |k, v| %w[labels face].include?(k) && sub['plan']['options'][k] != v }
      save_plan({ 'sub' => sub }, plan, 'Lot Settings', changed.empty? ? {} : { redraw: changed })
      line.hidden = plan['options']['hide_original'] if line && line.valid?
      Tools::Slicer.active.reload if Tools::Slicer.active
      { 'quiet' => true }
    end

    # --- labels of what is selected

    # What the label block of the window shows, for property lines or for lots.
    def label_state
      sub = Builder.subdivision
      if sub
        o = sub['plan']['options']
        on = o['labels'] != false
        look = sub['lots'].empty? ? Looks.current : Looks.of(sub['lots'].values.first)
        return { 'lots' => true, 'caption' => on ? (look['caption'].to_s.empty? ? (look['area'] && look['area_as'] != 'none' ? 'both' : 'name') : look['caption']) : 'none', 'corners' => on && look['lot_corners'] == true, 'bearings' => on && look['bearings'] != false,
                 'face' => face_state(sub['lots'].values) }
      end
      lines = numbered_lines
      return nil if lines.empty?
      look = Looks.of(lines[0])
      area = look['area'] && look['area_as'] != 'none'
      caption = look['caption'].to_s.empty? ? (area ? 'area' : 'none') : look['caption']
      { 'lots' => false, 'caption' => look['text'] ? caption : 'none', 'corners' => look['text'] && look['corners'],
        'bearings' => look['text'] && look['bearings'], 'name' => lines.size == 1 ? lines[0].name : nil, 'face' => face_state(lines) }
    end

    # 'bearings' only comes along when it was changed: otherwise the style decides.
    def set_labels(p)
      Builder.step_out
      caption = p['caption']
      raise ArgumentError, "Unknown label: #{caption}" unless Builder::CAPTIONS.include?(caption)
      sub = Builder.subdivision
      chosen = { 'caption' => caption, 'corners' => p['corners'] == true }
      chosen['bearings'] = p['bearings'] == true if p.key?('bearings')
      return label_lots(sub, chosen) if sub
      lines = require_numbered
      name = p['name'].to_s.strip
      Builder.operation('Change Labels') do
        lines.each do |line|
          line.name = name unless name.empty? || lines.size > 1
          look = Looks.of(line)
          own = (look['own'] || {}).merge('text' => true).merge(chosen)
          Looks.redraw_line(line, look.merge(own).merge('own' => own))
        end
      end
      { 'quiet' => true, 'context' => context }
    end

    def label_lots(sub, chosen)
      plan = sub['plan'].merge('options' => sub['plan']['options'].merge('labels' => true).merge(chosen))
      save_plan({ 'sub' => sub }, plan, 'Change Labels', { redraw: { 'labels' => true }.merge(chosen) })
      Tools::Slicer.active.reload if Tools::Slicer.active
      { 'quiet' => true, 'context' => context }
    end

    # --- dividing automatically

    # Lots of equal size, or of one area, as slices next to each other.
    def auto_plan(p)
      work = slicing
      plan = work['plan']
      options = { 'mode' => p['mode'] == 'area' ? 'area' : 'equal', 'count' => p['count'], 'area' => p['metric'] || p['mode'] != 'area' ? p['area'] : Units.read_area(p['area']).to_s,
                  'method' => 'parallel', 'direction' => p['direction'] }
      pieces = Subdivide.split(plan['points'], plan['bulges'], options)
      if options['mode'] == 'equal' # to the last digit, curves included
        each = SurveyMath.signed_area(plan['points'], plan['bulges']).abs / pieces.size
        pieces.each { |lot| lot['area'] = each }
      end
      made = Slices.from_lots(plan['points'], plan['bulges'], pieces)
      # With lots of a set area, the last one is what is left.
      [work, plan.merge(made).merge('rest' => options['mode'] == 'area' ? [made['root']] : [])]
    end

    def lot_report(plan, names = {})
      lots = Slices.evaluate(plan)[0].sort
      lines = lots.map { |id, l| "#{names[id] || "Lot #{id}"}: #{Units.area(l['area'])}" }
      total = lots.inject(0.0) { |s, (_, l)| s + l['area'] }
      (lines + ["Total: #{Units.area(total)}"]).join("\n")
    end

    # Shows the lots over the model without making anything.
    def check_auto(p)
      work, plan = auto_plan(p)
      Tools.choose(Tools::PreviewLots.new(plan, work['frame']))
      { 'message' => "Preview (nothing created yet):\n#{lot_report(plan)}" }
    end

    def create_auto(p)
      work, plan = auto_plan(p)
      Tools.choose(nil)
      names = Slices.numbers(plan).map { |id| [id, "Lot #{id}"] }.to_h
      save_plan(work, plan, 'Divide Automatically', names)
      { 'divided' => true, 'message' => "Created #{names.size} lots.\n#{lot_report(plan)}" }
    end

    # Takes the lots away and brings the undivided parcel back.
    def remove_subdivision(_p)
      sub = require_subdivision
      count = sub['lots'].size
      Tools.choose(nil)
      parcel, strays = clear_subdivision(sub, 'Remove Subdivision')
      stray = strays > 0 ? "\nLots that were moved or copied elsewhere were left as they are." : ''
      { 'message' => "Subdivision removed: #{count} lots.#{parcel ? ' The undivided property line is back.' : ''}\nUndo brings the lots back.#{stray}" }
    end

    # Returns the property line that is back, or nil, and how many lots stayed.
    def clear_subdivision(sub, title)
      Builder.leave_groups
      parcel = Builder.operation(title) do
        sub = Builder.gather(sub)
        box = sub['box']
        Builder.check_not_divided(box, sub['lots'].values)
        place = box.transformation * sub['local']
        line = undivided(sub['plan'], place, box.parent.entities, sub['lots'].values.map { |g| Looks.of(g) }.first)
        Follow.join(box, line, true) if sub['strays'].zero?
        sub['strays'].zero? ? box.erase! : sub['lots'].each_value(&:erase!)
        line
      end
      parcel && Builder.around(parcel) ? select_box(Builder.around(parcel)) : select_only([parcel].compact)
      [parcel, sub['strays']]
    end

    # The property line that was divided, where the lots are now. nil if a face was.
    # look: that of a lot, for a line that has to be drawn again.
    def undivided(plan, place, home, look = nil)
      return nil unless plan['original']
      line = Sketchup.active_model.find_entity_by_persistent_id(plan['original'])
      if line && line.valid?
        line.hidden = false
        # Lots that were moved take the parcel with them.
        line.transform!(place) unless Builder.lot_data(line) || Builder.same_place?(place, Geom::Transformation.new)
        return line
      end
      # It was deleted, or belongs to another copy: draw it again.
      line = Builder.draw_lot(nil, { 'points' => plan['points'], 'bulges' => plan['bulges'] }, 'Property Line', plan, home, place, look && look.merge('caption' => ''), { 'labels' => false })
      look = Looks.of(line)
      Looks.redraw_line(line, look.merge('own' => {}, 'text' => Looks.styles('lines')[look['lines_style'] || 'Standard']['text']))
      line
    end

    # What is selected in the model, so the dialog can offer what fits.
    def context
      picked = Builder.chosen
      groups = picked.grep(Sketchup::Group)
      kind = ->(name) { groups.find { |g| g.get_attribute(Builder::DICT, 'kind') == name } }
      line = kind.call('property_line')
      face = picked.grep(Sketchup::Face).first
      topo = kind.call('toposolid')
      info = { 'detail' => Detail.state, 'scales' => Scales.state, 'styled' => { 'lines' => Looks.with_lots(picked).count { |e| Looks.line?(e) }, 'contours' => picked.map { |e| Looks.contours(e) }.compact.uniq.size },
               'numbered' => numbered_state, 'sides' => sides_state, 'join' => join_state, 'join_sides' => join_sides?, 'here' => Quick.here,
               'picked' => picked.size, 'guides' => picked.count { |e| e.is_a?(Sketchup::ConstructionPoint) }, 'label' => label_state, 'style' => style_state, 'units' => Units.state, 'open' => folds, 'kind' => nil, 'edges' => Builder.boundary_edges.size, 'outline' => outline_state,
               'labels' => groups.count { |g| Labels.label?(g) }, 'label_style' => Labels.state(groups), 'clip' => !(line || face).nil?,
               'solids' => picked.count { |e| Voids.candidate?(e) }, 'pid' => picked.size == 1 && Voids.container?(picked[0]) ? picked[0].persistent_id : nil }
      box = groups.find { |g| Builder.subdivision_box(g) }
      lot = groups.map { |g| Builder.lot_data(g) }.compact.first
      if box || lot
        info.merge(subdivision_state(box ? Builder.subdivision_in(box) : Builder.subdivision))
      elsif topo && !lot
        data = Builder.topo_data(topo)
        info.merge('kind' => 'toposolid', 'name' => topo.name, 'follows' => Follow.name_of(topo), 'reshaped' => TopoEdit.reshaped?(data), 'spacing' => spacing_state(topo, data))
      elsif (spacing = spacing_state(nil, nil))
        info.merge('spacing' => spacing)
      elsif line && !line.get_attribute(Builder::DICT, 'closed')
        info.merge('kind' => 'open_line', 'clip' => false)
      elsif line || face
        parcel = Builder.parcel_from_selection
        info.merge('kind' => 'parcel',
                   'name' => parcel['entity'] ? parcel['entity'].name : 'Face',
                   'total' => SurveyMath.signed_area(parcel['points'], parcel['bulges']).abs)
      else
        info
      end
    end

    def subdivision_state(sub)
      lots = Slices.evaluate(sub['plan'])[0]
      rows = sub['lots'].select { |id, _| lots[id] }.sort.map { |id, g| { 'id' => id, 'name' => g.name, 'area' => lots[id]['area'] } }
      options = sub['plan']['options']
      { 'kind' => 'subdivision', 'id' => sub['plan']['id'], 'name' => "#{rows.size} lots", 'clip' => true, 'lots' => rows,
        'ground' => sub['box'] && Follow.sliced?(sub['box'], sub['plan']),
        'rest' => Slices.rest_of(sub['plan']), 'outs' => outs_state(sub['plan']),
        'total' => lots.values.inject(0.0) { |s, l| s + l['area'] }, 'labels' => options['labels'] != false,
        'hide_original' => options['hide_original'] != false, 'face' => face_state(sub['lots'].values) == true }
    end

    # Land that belongs to no lot.
    def outs_state(plan)
      Slices.outs(plan).map { |id| [id, Slices.left_out(plan, id)] }.select(&:last).map { |id, lot| { 'id' => id, 'area' => lot['area'] } }
    end

    def numbered_state
      lines = numbered_lines
      return nil if lines.empty?
      { 'count' => lines.size, 'closed' => lines.any? { |g| g.get_attribute(Builder::DICT, 'closed') },
        'open' => lines.any? { |g| !g.get_attribute(Builder::DICT, 'closed') },
        'changed' => lines.any? { |g| g.get_attribute(Builder::DICT, 'numbered_first') } }
    end

    # The selected toposolid no longer follows a line.
    def unlink_topo(_p)
      group = Builder.selected_toposolid || raise(ArgumentError, 'Select a toposolid first')
      Builder.operation('Unlink Toposolid') { Follow.release(group) }
      { 'message' => 'This toposolid keeps its own outline from now on.' }
    end

    # What the selected edges make: { 'closed', 'gap' } or { 'problem' }, or nil.
    def outline_state
      count = Builder.boundary_edges.size
      return nil if count.zero? || count > 2000 # too slow to follow every click
      found = Builder.boundary_from_edges
      { 'closed' => found['closed'], 'gap' => found['gap'], 'sides' => found['bulges'].size }
    rescue ArgumentError => e
      { 'problem' => e.message }
    end

    def finish_tool(_p)
      Tools.choose(nil)
      { 'quiet' => true }
    end

    def pick_direction(p)
      Tools.choose(Tools::PickDirection.new(p['pick'], slicing['frame']))
      { 'quiet' => true }
    end

    # --- coordinates -----------------------------------------------------------

    # Everything the Coordinates tab shows.
    def coordinates_info
      point = Builder.reference_point
      e, n, z = Builder.to_survey(point) if point
      { 'origin' => Builder.origin, 'origin_z' => Builder.origin_z,
        'reference' => point && format('E %.3f, N %.3f, elevation %.3f m', e, n, z),
        'label_types' => Labels.shown_types, 'text_fonts' => Labels.fonts?, 'drawing_scale' => Looks.drawing_scale, 'scale_set' => Looks.scale_set?,
        'label_type' => Labels.current, 'north' => north_info, 'model_colors' => Looks.model_colors }
    end

    def get_coordinates(_p)
      coordinates_info.merge('quiet' => true)
    end

    # Tools hold survey coordinates, so none may run while the origin changes.
    def change_origin(title)
      Tools.choose(nil)
      before = Builder.origin_z
      Builder.operation(title) do
        yield
        Builder.refresh_contours if Builder.origin_z != before
        Labels.refresh
      end
    end

    # --- north

    def north_info
      %w[true project].map { |k| [k, { 'text' => North.text(k), 'scene' => !North.scene(k).nil? }] }.to_h
    end

    def which_north(p)
      p['which'] == 'true' ? 'true' : 'project'
    end

    def set_north(p)
      turn_north(which_north(p), North.read(p['angle'].to_s.strip.empty? ? '0' : p['angle']))
    end

    # Its scene turns along, if there is one.
    def turn_north(which, degrees)
      Builder.operation("Set #{North::SCENES[which]}") do
        North.set(which, degrees)
        North.save_scene(which) if North.scene(which)
      end
      coordinates_info.merge('quiet' => true)
    end

    def pick_north(p)
      which = which_north(p)
      tool = Tools::PickDirection.new(p['pick']) { |degrees| Dialog.north_changed(turn_north(which, degrees)) }
      Tools.choose(tool)
      { 'quiet' => true }
    end

    def north_scenes(_p)
      Builder.operation('North Scenes') { %w[true project].each { |k| North.save_scene(k) } }
      coordinates_info.merge('message' => "Scenes \"True North\" and \"Project North\" are saved: views from the top, each with its north upwards.")
    end

    def show_north(p)
      page = North.scene(which_north(p)) || raise(ArgumentError, 'Save the scenes first')
      Sketchup.active_model.pages.selected_page = page
      { 'quiet' => true }
    end

    def pick_reference(_p)
      Tools.choose(Tools::PickPoint.new)
      { 'quiet' => true }
    end

    def set_reference(p)
      raise ArgumentError, 'Press "Pick a point" and click it in the model first' unless p['point'].is_a?(Array)
      e = SurveyMath.field(p['e'], 'Easting')
      n = SurveyMath.field(p['n'], 'Northing')
      raise ArgumentError, 'Enter both Easting and Northing' unless e && n
      z = SurveyMath.field(p['z'], 'Elevation')
      point = Geom::Point3d.new(*p['point'].map(&:to_f))
      change_origin('Set Coordinates at Point') { Builder.set_coordinates_at(point, e, n, z) }
      z = Builder.to_survey(point)[2]
      coordinates_info.merge('message' => format("That point is now E %.3f, N %.3f, elevation %.3f m.\nNothing was moved. New imports will line up with it.\n" \
                                                       'Save the model to keep it.', e, n, z))
    end

    def save_origin(p)
      e = SurveyMath.field(p['e'], 'Easting')
      n = SurveyMath.field(p['n'], 'Northing')
      raise ArgumentError, 'Enter both Easting and Northing' unless e && n
      z = SurveyMath.field(p['z'], 'Elevation')
      change_origin('Set Survey Origin') { Builder.set_origin(e, n, z) }
      coordinates_info.merge('message' => "The SketchUp origin is now E #{e}, N #{n}, elevation #{Builder.origin_z} (m).")
    end

    def reset_origin(_p)
      change_origin('Reset Survey Origin') { Builder.clear_origin }
      coordinates_info.merge('message' => 'Coordinates cleared. The next import with large coordinates sets them again.')
    end

    def inspect_points(_p)
      Tools.choose(Tools::InspectPoints.new)
      { 'quiet' => true }
    end

    # --- coordinate labels -------------------------------------------------------

    # Saves the form as a type and redraws the labels that use it.
    def save_label_type(p)
      name, count = store_label_type(p)
      coordinates_info.merge('message' => "Style \"#{name}\" saved. #{count} label(s) updated.", 'context' => context, 'label_shown' => name)
    end

    # use: whether new labels get it from now on.
    def store_label_type(p, use = false)
      name = p['name'].to_s
      all = Labels.types
      raise ArgumentError, "There is no label style called \"#{name}\"" unless all.key?(name)
      props = Labels.check(p['props'] || {})
      # The scale is that of the model, so it is no change of the style.
      props['scale'] = all[name]['scale'] if Looks.scale_set?
      now = use ? name : Labels.current
      return [name, 0] if all[name] == props && Labels.current == now
      used = Labels.all.select { |g| Labels.type_of(g, all) == name }
      Builder.operation('Edit Label Style') do
        Looks.drawing_scale = Looks.drawing_scale('paper_scale' => all[name]['scale']) if props['style'] == 'flat' && !Looks.scale_set?
        Labels.store(all.merge(name => props), now)
        Labels.refresh(used)
      end
      [name, used.size]
    end

    def new_label_type(p)
      all = Labels.types
      name = free_label_style(p['name'], all)
      props = Labels.check(p['props'] || {})
      gets = { 'selected' => Builder.selected.select { |e| Labels.label?(e) }, 'all' => Labels.all }[p['give']] || []
      Builder.operation('New Label Style') do
        Labels.store(all.merge(name => props), p['use'] == false ? Labels.current : name)
        give_label(gets, name)
      end
      told = [("the #{gets.size} label(s)" unless gets.empty?), ('new labels' unless p['use'] == false)].compact
      coordinates_info.merge('message' => "Style \"#{name}\" made.#{" It is used for #{told.join(' and ')}." unless told.empty?}", 'context' => context, 'label_shown' => name)
    end

    def free_label_style(name, all, old = nil)
      name = name.to_s.strip
      raise ArgumentError, 'Type a name for the style' if name.empty?
      raise ArgumentError, 'That name is too long' if name.size > 60
      raise ArgumentError, "There is already a style called \"#{name}\"" if all.keys.any? { |n| n != old && n.casecmp(name).zero? }
      name
    end

    def pick_only(list)
      selection = Sketchup.active_model.selection
      selection.clear
      selection.add(list)
    end

    # Belongs inside an operation.
    def give_label(labels, name)
      labels.each { |g| g.set_attribute(Builder::DICT, 'type', name) }
      Labels.refresh(labels)
    end

    def rename_label_type(p)
      all = Labels.types
      old = p['name'].to_s
      raise ArgumentError, "There is no label style called \"#{old}\"" unless all.key?(old)
      name = free_label_style(p['to'], all, old)
      members = Labels.all.select { |g| Labels.type_of(g, all) == old }
      Builder.operation('Rename Label Style') do
        Labels.store(all.map { |n, v| [n == old ? name : n, v] }.to_h, Labels.current == old ? name : Labels.current)
        members.each { |g| g.set_attribute(Builder::DICT, 'type', name) }
      end
      coordinates_info.merge('message' => "Renamed to \"#{name}\".", 'context' => context, 'label_shown' => name)
    end

    # The style chosen from the list: for the selected labels, or else for new ones.
    def give_label_type(p)
      name = p['name'].to_s
      raise ArgumentError, "There is no label style called \"#{name}\"" unless Labels.types.key?(name)
      labels = Builder.selected.select { |e| Labels.label?(e) }
      Builder.operation('Change Label Style') do
        labels.empty? ? Labels.store(Labels.types, name) : give_label(labels, name)
      end
      total = Labels.all.size
      told = "#{labels.size} label(s) now have the style \"#{name}\"."
      told = "New labels get the style \"#{name}\".#{" The #{total} already there keep theirs: select them to change them." if total > 0}" if labels.empty?
      coordinates_info.merge('message' => told, 'context' => context, 'label_shown' => name)
    end

    def delete_label_type(p)
      name = p['name'].to_s
      all = Labels.types
      raise ArgumentError, 'The last style cannot be deleted' if all.size < 2
      used = Labels.all.select { |g| Labels.type_of(g, all) == name }
      unless used.empty?
        pick_only(used)
        raise ArgumentError, "#{used.size} label(s) use this style. They are selected now: choose another style for them in the list, then delete this one."
      end
      all.delete(name)
      Builder.operation('Delete Label Style') { Labels.store(all, all.key?(Labels.current) ? Labels.current : all.keys.first) }
      coordinates_info.merge('message' => "Style \"#{name}\" deleted.", 'context' => context)
    end

    def place_labels(p)
      store_label_type(p, true) if p['name']
      raise ArgumentError, 'Close the open group first. Labels stay outside groups.' if Sketchup.active_model.active_path
      Tools.choose(Tools::PlaceLabel.new)
      coordinates_info.merge('quiet' => true)
    end

    def assign_label_type(p)
      labels = Sketchup.active_model.selection.select { |e| Labels.label?(e) }
      raise ArgumentError, 'Select one or more coordinate labels first' if labels.empty?
      store_label_type(p)
      Builder.operation('Change Label Style') { give_label(labels, p['name']) }
      coordinates_info.merge('message' => "#{labels.size} label(s) changed to \"#{p['name']}\".")
    end

    def update_labels(_p)
      loose = Builder.operation('Update Coordinate Labels') { Labels.update_all }
      message = "#{Labels.all.size} label(s) updated."
      return { 'message' => message } if loose.empty?
      pick_only(loose)
      { 'message' => "#{message} Check #{loose.size}: nothing is at the point, so they cannot follow anything. They are selected now. " \
                     'Delete them, or place them again on a corner, line, face or guide point.', 'warn' => true }
    end

    # All label types become texts of SketchUp, which keep one size on screen and paper.
    def labels_one_size(_p)
      all = Labels.types
      flat = all.select { |_, props| props['style'] == 'flat' }.keys
      used = Labels.all.select { |g| flat.include?(g.get_attribute(Builder::DICT, 'type')) || !all.key?(g.get_attribute(Builder::DICT, 'type')) }
      Builder.operation('Labels of One Size') do
        flat.each { |name| all[name] = all[name].merge('style' => 'screen') }
        Labels.store(all, Labels.current)
        Labels.refresh(used)
      end
      coordinates_info.merge('message' => "#{used.size} label(s) now keep their size at any zoom and scale.")
    end

    # Of the selected labels, or else of all.
    def labels_near(_p)
      raise ArgumentError, 'Close the open group first' if Sketchup.active_model.active_path
      chosen = Sketchup.active_model.selection.select { |e| Labels.label?(e) }
      chosen = Labels.all if chosen.empty?
      raise ArgumentError, 'There are no coordinate labels yet' if chosen.empty?
      count = Builder.operation('Bring Label Texts Near') { Labels.bring_near(Sketchup.active_model.active_view, chosen) }
      { 'message' => "#{count} of #{chosen.size} label text(s) moved next to their points, for this view." }
    end

    # The font of SketchUp's texts can only be set by hand before version 2026.2.
    def text_settings(_p)
      UI.show_model_info('Text')
      { 'quiet' => true }
    end

    def require_file(p)
      path = p['file'].to_s
      raise ArgumentError, 'Choose a file first' if path.empty?
      raise ArgumentError, "File not found: #{path}" unless File.file?(path)
      path
    end
  end
end
