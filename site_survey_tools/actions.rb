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
      lines = ["Corners: #{b['points'].size}", "Perimeter: #{format('%.3f', per)} m"]
      if b['closed']
        area = SurveyMath.signed_area(b['points'], b['bulges']).abs
        lines << "Area: #{format('%.3f', area)} sq.m (#{format('%.4f', area / 10_000.0)} ha)"
        lines << "Shown as: #{Builder.area_text(area, units)}" if %w[ft2 acre m2_ft2].include?(units)
      else
        lines << 'Open line (does not close, so no area)'
      end
      if b['misclosure']
        lines << "Closure error: #{format('%.4f', b['misclosure'])} m"
        lines << "Precision: 1 : #{b['precision'].round}" if b['precision']
      end
      lines << b['note'] if b['note']
      lines.join("\n")
    end

    def check_boundary(p)
      { 'message' => boundaries(p).map { |b| describe(b, p['area_as']) }.join("\n\n") }
    end

    def create_boundary(p)
      list = boundaries(p)
      options = { 'labels' => p['labels'] != false, 'name' => p['name'], 'area_as' => p['area_as'],
                  'text_height' => p['text_height'], 'elevation' => p['elevation'] }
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

    # The one selected property line whose corners can be numbered. Lots have none.
    def numbered_line
      found = Sketchup.active_model.selection.to_a.select { |e| Looks.line?(e) && Builder.lot_data(e).nil? }
      found.size == 1 ? found[0] : nil
    end

    def require_numbered
      numbered_line || raise(ArgumentError, 'Select one property line first')
    end

    def pick_corner(_p)
      line = require_numbered
      raise ArgumentError, 'An open line starts at one of its ends. Use Reverse direction.' unless line.get_attribute(Builder::DICT, 'closed')
      Sketchup.active_model.select_tool(Tools::PickCorner.new(line) { |i| start_at(line, i) })
      { 'quiet' => true }
    end

    # Makes corner number i (from 0) corner 1.
    def start_at(line, i)
      Builder.operation('Set Corner 1') { Builder.renumber(line) { |points, bulges| [points.rotate(i), bulges.rotate(i)] } }
    end

    def reverse_corners(_p)
      line = require_numbered
      closed = line.get_attribute(Builder::DICT, 'closed')
      Builder.operation('Reverse Corners') { Builder.renumber(line) { |points, bulges| Builder.reversed(points, bulges, closed) } }
      { 'message' => 'Direction reversed. The bearings now run the other way.' }
    end

    def reset_corners(_p)
      line = require_numbered
      first = line.get_attribute(Builder::DICT, 'numbered_first')
      raise ArgumentError, 'The corners still have their first numbering' unless first
      data = JSON.parse(first)
      Builder.operation('Reset Corners') { Builder.renumber(line, data['points'], data['bulges']) }
      { 'message' => 'The first numbering is back.' }
    end

    def load_courses(p)
      data = Readers.boundary_from_csv(Readers.read_text(require_file(p)))
      raise ArgumentError, 'This CSV holds coordinates. Use the CSV source to create it.' unless data['kind'] == 'courses'
      { 'courses' => data['courses'], 'message' => "Loaded #{data['courses'].size} courses." }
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
      if p['source'] == 'draw'
        Sketchup.active_model.select_tool(Tools::PlacePoints.new(options))
        return { 'quiet' => true }
      end
      boundary = nil
      if p['clip']
        boundary = Builder.boundary_from_selection
        raise ArgumentError, 'Select a closed property line (or a face) to clip to' unless boundary
      end
      pts, note = topo_points(p)
      info = Builder.operation('Create Toposolid') { Builder.toposolid(pts, boundary, options) }
      model = Sketchup.active_model
      model.selection.clear
      model.selection.add(info['group'])
      model.active_view.zoom(info['group'])
      solid = Builder.solid?(info['group'])
      { 'message' => [
        'Toposolid created.', note,
        "Surface points: #{info['points']}, triangles: #{info['triangles']}",
        "Elevation: #{format('%.3f', info['min_z'])} to #{format('%.3f', info['max_z'])} m",
        "Solid: #{solid ? 'yes (watertight)' : 'no (check the boundary for crossing lines)'}",
        Builder.far_note(info['group'])
      ].compact.join("\n") }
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
        Sketchup.active_model.select_tool(tool)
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
        Builder.drawn_toposolid(sketch.points, sketch.bulges, p, &height)
      end
      Sketchup.active_model.select_tool(nil)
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
      data = yield Builder.topo_data(group)
      Builder.operation(title) { Builder.render_topo(group, data) }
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
      Sketchup.active_model.select_tool(tool)
      { 'quiet' => true }
    end

    def support_ground(p)
      group = require_target(p)
      offset = SurveyMath.field(p['offset'], 'Offset', 0.0)
      tool = Tools::PickSupport.new(group) do |points, face|
        change_ground(group, 'Meet Support') { |data| meet_support(data, points, face, offset) }
      end
      Sketchup.active_model.select_tool(tool)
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
      Sketchup.active_model.select_tool(Tools::EditOutline.new(require_target(p)))
      { 'quiet' => true }
    end

    # --- how lines, text and contours look ------------------------------------------

    # Everything the panel behind the gear shows.
    def looks_get(_p = nil)
      picked = Looks::PARTS.map { |part| [part, Looks.targets(part, 'selected').first] }.to_h
      { 'quiet' => true,
        'styles' => Looks::PARTS.map { |part| [part, Looks.styles(part)] }.to_h,
        'styles_used' => Looks::PARTS.map { |part| [part, Looks.in_use(part)] }.to_h,
        'picked' => picked.map { |part, g| [part, g && Looks.of(g).select { |k, _| Looks.keys_of(part).include?(k) || k == "#{part}_style" }] }.to_h,
        'look_types' => Looks.types, 'look_tags' => Looks.tags, 'look_colors' => Looks.colors_shown?,
        'model_colors' => Looks.model_colors }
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
      Sketchup.active_model.select_tool(nil)
      used = Looks.users(part, name)
      Builder.operation('Save Survey Style') do
        keep_styles(part, Looks.styles(part).merge(name => values))
        used.each { |g| restyle(part, g, values, name, Looks.of(g)['own']) }
      end
      style_done("Style \"#{name}\" saved. #{used.size} updated in the model.", name)
    end

    # A new style with the values shown.
    def looks_duplicate(p)
      part = style_part(p)
      name = free_style(p)
      values = style_values(p)
      Builder.operation('New Survey Style') { keep_styles(part, Looks.styles(part).merge(name => values)) }
      style_done("Style \"#{name}\" made.", name)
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

    # Gives lines the values shown. They belong to the style if those are its own.
    def looks_apply(p)
      part = style_part(p)
      found = Looks.targets(part, p['scope'], p['scope_tag'])
      if found.empty?
        what = part == 'contours' ? 'contours or toposolid' : 'property lines or lots'
        raise ArgumentError, p['scope'] == 'selected' ? "Select #{what} in the model first" : "There are no #{what} there"
      end
      values = style_values(p)
      name = p['name'].to_s
      name = nil unless Looks.styles(part)[name] == values
      Sketchup.active_model.select_tool(nil)
      Builder.operation('Change Survey Style') { found.each { |g| restyle(part, g, values, name) } }
      note = name ? "Style \"#{name}\" given to" : 'Changed'
      style_done("#{note} #{found.size} #{part == 'contours' ? 'contour group(s)' : 'line(s) or lot(s)'}.", p['name'])
    end

    # own: settings that this line has for itself.
    def restyle(part, group, values, name, own = nil)
      look = Looks.of(group).merge(values).merge("#{part}_style" => name)
      return Looks.restyle_contours(group, look) if part == 'contours'
      Looks.redraw_line(group, look.merge(own || {}).merge('own' => own || {}))
    end

    def match_color(_p)
      Sketchup.active_model.select_tool(Tools::MatchColor.new)
      { 'quiet' => true }
    end

    def looks_colors(p)
      Looks.show_colors
      looks_get(p)
    end

    def about(_p)
      { 'message' => about_text }
    end

    def about_text
      doctor = Voids.doctor? ? 'found' : 'not installed'
      ["Site Survey Tools #{VERSION}", 'by JNR Site Survey Tools', '',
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

    def cut_copies(p)
      group = require_target(p)
      entity = Voids.find(p['pid']) || raise(ArgumentError, 'That solid is no longer in the model')
      copies = entity.definition.instances.select { |e| e.parent == group.parent }
      row = (Builder.topo_data(group)['voids'] || []).find { |r| r['pid'] == p['pid'] } || {}
      add_voids(group, copies, Voids.settings_of(row).select { |k, _| Voids::DEFAULTS.key?(k) })
    end

    def cut_pick(p)
      Sketchup.active_model.select_tool(Tools::PickSolids.new(require_target(p)))
      { 'quiet' => true }
    end

    def cut_draw(p)
      group = require_target(p)
      options = { 'shape' => p['shape'], 'sides' => SurveyMath.field(p['sides'], 'Sides', 6).to_i,
                  'depth' => SurveyMath.field(p['depth'], 'Depth'), 'level' => SurveyMath.field(p['level'], 'Bottom level') }
      raise ArgumentError, 'Sides must be 3 to 100' unless options['sides'].between?(3, 100)
      raise ArgumentError, 'Depth must be more than 0' if options['depth'] && options['depth'] <= 0
      Sketchup.active_model.select_tool(Tools::DrawVoid.new(group, options))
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
      Sketchup.active_model.select_tool(tool)
      { 'quiet' => true }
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
      Builder.operation('Reset Topo Shape') { Builder.render_topo(group, data) }
      { 'message' => 'Shape reset to the original points.' }
    end

    LOT_KEYS = %w[mode count area by side lots method direction corner reverse
                  labels text_height hide_original].freeze

    # The parts of the form that decide where the division lines go.
    def shape_of(o)
      size = case o['mode']
             when 'unequal'
               sizes = (o['lots'] || []).map { |l| l['size'].to_s.strip }
               sizes[-1] = '' unless o['by'] == 'ratio' || sizes.empty?
               [o['by'], sizes, o['by'] == 'frontage' ? o['side'].to_s : nil]
             when 'area' then [o['count'].to_s, o['area'].to_s.strip]
             else [o['count'].to_s]
             end
      line = o['method'] == 'fan' ? o['corner'].to_s : o['direction'].to_s.strip
      [o['mode'], size, o['method'], line, o['reverse'] == true]
    end

    def lot_names(count, options)
      rows = options['mode'] == 'unequal' ? options['lots'] || [] : []
      names = (1..count).map do |i|
        name = rows[i - 1] && rows[i - 1]['name'].to_s.strip
        name.nil? || name.empty? ? "Lot #{i}" : name
      end
      names[-1] = 'Remainder' if options['mode'] == 'area'
      names
    end

    def lot_report(lots, names)
      lines = lots.zip(names).map { |lot, name| "#{name}: #{format('%.2f', lot['area'])} sq.m" }
      total = lots.inject(0.0) { |s, l| s + l['area'] }
      (lines + ["Total: #{format('%.2f', total)} sq.m"]).join("\n")
    end

    def split_parcel(parcel, options)
      Subdivide.split(parcel['points'], parcel['bulges'], options)
    end

    # The subdivision being edited in the dialog, or nil when making a new one.
    def edited_subdivision(p)
      id = p['editing'].to_s
      return nil if id.empty?
      Builder.subdivision(id) || raise(ArgumentError, 'Those lots are no longer in the model')
    end

    # What a subdivision looks like in the form.
    def form_of(sub)
      data = sub['data']
      form = data['options'].dup
      parcel = sub['parcel']
      areas = split_parcel(parcel, form.merge('areas' => data['areas'])).map { |l| l['area'] }
      moved = !data['areas'].nil?
      form.merge!('mode' => 'unequal', 'by' => 'area') if moved
      sizes = !moved && form['mode'] == 'unequal' ? form['lots'].map { |l| l['size'] } : areas.map { |a| format('%.2f', a) }
      names = lot_names(areas.size, form)
      sub['lots'].each { |g| names[Builder.lot_data(g)['index']] = g.name }
      form['by'] ||= 'area'
      form.merge('id' => data['id'], 'lots' => names.first(areas.size).zip(sizes).map { |n, s| { 'name' => n, 'size' => s } },
                 'total' => areas.inject(0.0, :+), 'sides' => sides_of(parcel), 'areas' => areas)
    end

    def sides_of(parcel)
      points = parcel['points']
      points.each_index.map do |i|
        { 'length' => SurveyMath.distance(points[i], points[(i + 1) % points.size]).round(3),
          'curved' => (parcel['bulges'][i] || 0.0).abs > 1e-9 }
      end
    end

    # Draws the lots over the model without creating anything.
    def check_subdivide(p)
      sub = edited_subdivision(p)
      parcel = sub ? sub['parcel'] : Builder.parcel_from_selection
      lots = split_parcel(parcel, p)
      names = lot_names(lots.size, p)
      Sketchup.active_model.select_tool(Tools::PreviewLots.new(lots, names, parcel['elevation'], sub && sub['transformation']))
      { 'areas' => lots.map { |l| l['area'] },
        'message' => "Preview (nothing created yet):\n#{lot_report(lots, names)}" }
    end

    # Areas for the form while sizes are typed. Errors go beside the sizes.
    def lot_areas(p)
      sub = edited_subdivision(p)
      parcel = sub ? sub['parcel'] : Builder.parcel_from_selection
      lots = split_parcel(parcel, p)
      preview = Tools::PreviewLots.active
      preview.update(lots, lot_names(lots.size, p)) if preview
      { 'quiet' => true, 'areas' => lots.map { |l| l['area'] } }
    rescue ArgumentError => e
      { 'quiet' => true, 'areas_error' => e.message }
    end

    # New sizes that put a division line of unequal lots through a clicked place:
    # the one that is nearest already. Its two lots share the difference.
    def place_division(p)
      sub = edited_subdivision(p)
      parcel = sub ? sub['parcel'] : Builder.parcel_from_selection
      points = parcel['points']
      place = Builder.to_survey(Geom::Point3d.new(p['point'][0].to_f, p['point'][1].to_f, 0))[0, 2]
      line = Subdivide.line_at(points, parcel['bulges'], p, place)
      raise ArgumentError, 'That line does not cross the parcel. Only its direction is used.' unless line
      list = begin
        split_parcel(parcel, p).map { |l| l['area'] }
      rescue ArgumentError # no sizes yet, or sizes that do not fit
        total = SurveyMath.signed_area(points, parcel['bulges']).abs
        Array.new(p['lots'].size, total / p['lots'].size)
      end
      ends = list.each_index.map { |i| list[0..i].inject(0.0, :+) }
      i = (0...list.size - 1).min_by { |k| (ends[k] - line['area']).abs }
      moved = line['area'] - ends[i]
      list[i] += moved
      list[i + 1] -= moved
      raise ArgumentError, 'That line leaves nothing for one of the lots' if list.min < 0.01
      { 'quiet' => true, 'placed' => list }
    end

    def pick_side(p)
      sub = edited_subdivision(p)
      parcel = sub ? sub['parcel'] : Builder.parcel_from_selection
      Sketchup.active_model.select_tool(Tools::PickSide.new(parcel, sub && sub['transformation']))
      { 'quiet' => true }
    end

    def create_subdivide(p)
      parcel = Builder.parcel_from_selection
      lots = split_parcel(parcel, p)
      names = lot_names(lots.size, p)
      original = parcel['entity']
      Sketchup.active_model.select_tool(nil)
      groups = Builder.operation('Subdivide Lot') do
        # Before the coordinates are stored: this can move the origin.
        Builder.ensure_origin(parcel['points'].first, true)
        corners = parcel['points'].map do |e, n|
          q = Builder.to_model(e, n, parcel['elevation'])
          [q.x.to_f, q.y.to_f, q.z.to_f]
        end
        data = { 'id' => "#{Time.now.to_i}-#{rand(1_000_000_000)}",
                 'parcel' => { 'points' => corners, 'bulges' => parcel['bulges'] },
                 'options' => p.select { |k, _| LOT_KEYS.include?(k) },
                 'original' => original && original.persistent_id }
        made = Builder.draw_lots(lots, data, names, parcel)
        original.hidden = true if original && p['hide_original'] != false
        made
      end
      select_only(groups)
      { 'subdivision' => form_of(Builder.subdivision_of(groups.first)),
        'message' => "Created #{groups.size} lots.\n#{lot_report(lots, names)}" }
    end

    def select_only(entities)
      selection = Sketchup.active_model.selection
      selection.clear
      selection.add(entities)
    end

    def require_subdivision
      Builder.subdivision ||
        raise(ArgumentError, 'Select a lot first. Lots made before version 1.2 cannot be edited: subdivide them again.')
    end

    # Puts the settings of the selected lot's subdivision back in the form.
    def load_subdivision(_p)
      sub = require_subdivision
      { 'quiet' => true, 'subdivision' => form_of(sub) }
    end

    def update_subdivide(p)
      sub = edited_subdivision(p) || raise(ArgumentError, 'Select a lot to edit first')
      old = sub['data']
      form = form_of(sub)
      options = p.select { |k, _| LOT_KEYS.include?(k) }
      options['text_height'] ||= old['options']['text_height']
      areas = nil
      names = nil
      if shape_of(options) == shape_of(form) # only names or labels changed: keep the exact lines
        names = lot_names(form['lots'].size, options) if options['mode'] == 'unequal'
        areas = old['areas']
        options = options.merge(old['options'].select { |k, _| %w[mode count area by side method direction corner reverse].include?(k) })
        options['lots'] = old['options']['lots'] unless options['mode'] == 'unequal'
      end
      data = old.merge('options' => options, 'areas' => areas)
      lots = split_parcel(sub['parcel'], options.merge('areas' => areas))
      kept = sub['lots']
      names ||= kept.map(&:name) if options['mode'] != 'unequal' && kept.size == lots.size && options['mode'] == form['mode']
      names ||= lot_names(lots.size, options)
      Builder.check_not_divided(sub, kept)
      Sketchup.active_model.select_tool(nil)
      groups = Builder.operation('Edit Subdivision') do
        original = old['original'] && Sketchup.active_model.find_entity_by_persistent_id(old['original'])
        original.hidden = options['hide_original'] != false if original && original.valid?
        Builder.draw_lots(lots, data, names, sub['parcel'], kept, sub)
      end
      select_only(groups)
      stray = sub['strays'] > 0 ? "\nLots that were moved or copied elsewhere were left as they are." : ''
      { 'subdivision' => form_of(Builder.subdivision_of(groups.first)),
        'message' => "Updated: #{groups.size} lots.\n#{lot_report(lots, names)}#{stray}" }
    end

    # Takes the lots away and brings the undivided parcel back.
    def remove_subdivision(p)
      sub = edited_subdivision(p) || require_subdivision
      Builder.check_not_divided(sub, sub['lots'])
      pid = sub['data']['original']
      found = pid && Sketchup.active_model.find_entity_by_persistent_id(pid)
      Sketchup.active_model.select_tool(nil)
      parcel = Builder.operation('Remove Subdivision') do
        line = found && found.valid? ? found : nil
        if line
          line.hidden = false
          # Lots that were moved together take the parcel with them.
          line.transform!(sub['transformation']) unless Builder.lot_data(line) || Builder.same_place?(sub['transformation'], Geom::Transformation.new)
        elsif pid # it was deleted: draw it again
          line = Builder.property_line(sub['parcel'].merge('closed' => true, 'tie' => [], 'in_place' => true),
                                       'elevation' => sub['parcel']['elevation'], 'entities' => sub['entities'])
          line.transform!(sub['transformation'])
        end
        sub['lots'].each(&:erase!)
        line
      end
      select_only([parcel].compact)
      stray = sub['strays'] > 0 ? "\nLots that were moved or copied elsewhere were left as they are." : ''
      { 'removed' => true,
        'message' => "Subdivision removed: #{sub['lots'].size} lots.#{parcel ? ' The undivided property line is back.' : ''}\nUndo brings the lots back.#{stray}" }
    end

    # What is selected in the model, so the dialog can offer what fits.
    def context
      picked = Sketchup.active_model.selection.to_a
      groups = picked.grep(Sketchup::Group)
      kind = ->(name) { groups.find { |g| g.get_attribute(Builder::DICT, 'kind') == name } }
      line = kind.call('property_line')
      face = picked.grep(Sketchup::Face).first
      topo = kind.call('toposolid')
      info = { 'styled' => { 'lines' => picked.count { |e| Looks.line?(e) }, 'contours' => picked.map { |e| Looks.contours(e) }.compact.uniq.size },
               'numbered' => numbered_state, 'kind' => nil, 'edges' => Builder.boundary_edges.size, 'outline' => outline_state,
               'labels' => groups.count { |g| Labels.label?(g) }, 'clip' => !(line || face).nil?,
               'solids' => picked.count { |e| Voids.candidate?(e) }, 'pid' => picked.size == 1 && Voids.container?(picked[0]) ? picked[0].persistent_id : nil }
      lot = groups.map { |g| Builder.lot_data(g) }.compact.first
      if topo && !lot
        info.merge('kind' => 'toposolid', 'name' => topo.name)
      elsif line && !line.get_attribute(Builder::DICT, 'closed')
        info.merge('kind' => 'open_line', 'clip' => false)
      elsif line || face
        parcel = Builder.parcel_from_selection
        info.merge('kind' => lot ? 'lot' : 'parcel', 'id' => lot && lot['id'],
                   'name' => parcel['entity'] ? parcel['entity'].name : 'Face',
                   'total' => SurveyMath.signed_area(parcel['points'], parcel['bulges']).abs, 'sides' => sides_of(parcel))
      else
        info
      end
    end

    def numbered_state
      line = numbered_line
      line && { 'closed' => line.get_attribute(Builder::DICT, 'closed') == true, 'changed' => !line.get_attribute(Builder::DICT, 'numbered_first').nil? }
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
      Sketchup.active_model.select_tool(nil)
      { 'quiet' => true }
    end

    def pick_direction(p)
      sub = edited_subdivision(p)
      Sketchup.active_model.select_tool(Tools::PickDirection.new(p['pick'], sub && sub['transformation']))
      { 'quiet' => true }
    end

    def move_lines(_p)
      sub = require_subdivision
      Sketchup.active_model.select_tool(Tools::MoveDivisions.new(sub['lots'].first))
      { 'quiet' => true }
    end

    def apply_lot(p)
      tool = Tools::MoveDivisions.active || raise(ArgumentError, 'Press "Move lines" first')
      tool.set_area(SurveyMath.field(p['area'], 'Area') || raise(ArgumentError, 'Type an area'))
      { 'message' => lot_report(tool.pieces, tool.names) }
    end

    # --- coordinates -----------------------------------------------------------

    # Everything the Coordinates tab shows.
    def coordinates_info
      point = Builder.reference_point
      e, n, z = Builder.to_survey(point) if point
      { 'origin' => Builder.origin, 'origin_z' => Builder.origin_z,
        'reference' => point && format('E %.3f, N %.3f, elevation %.3f m', e, n, z),
        'label_types' => Labels.types, 'label_type' => Labels.current, 'model_colors' => Looks.model_colors }
    end

    def get_coordinates(_p)
      coordinates_info.merge('quiet' => true)
    end

    # Tools hold survey coordinates, so none may run while the origin changes.
    def change_origin(title)
      Sketchup.active_model.select_tool(nil)
      before = Builder.origin_z
      Builder.operation(title) do
        yield
        Builder.refresh_contours if Builder.origin_z != before
        Labels.refresh
      end
    end

    def pick_reference(_p)
      Sketchup.active_model.select_tool(Tools::PickPoint.new)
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
      Sketchup.active_model.select_tool(Tools::InspectPoints.new)
      { 'quiet' => true }
    end

    # --- coordinate labels -------------------------------------------------------

    # Saves the form as a type and redraws the labels that use it.
    def save_label_type(p)
      name, count = store_label_type(p)
      coordinates_info.merge('message' => "Type \"#{name}\" saved. #{count} label(s) updated.")
    end

    def store_label_type(p)
      name = p['name'].to_s
      all = Labels.types
      raise ArgumentError, "There is no label type called \"#{name}\"" unless all.key?(name)
      props = Labels.check(p['props'] || {})
      return [name, 0] if all[name] == props && Labels.current == name
      used = Labels.all.select { |g| g.get_attribute(Builder::DICT, 'type') == name }
      Builder.operation('Edit Label Type') do
        Labels.store(all.merge(name => props), name)
        Labels.refresh(used)
      end
      [name, used.size]
    end

    def new_label_type(p)
      name = p['name'].to_s.strip
      all = Labels.types
      raise ArgumentError, 'Type a name for the new type' if name.empty?
      raise ArgumentError, "There is already a type called \"#{name}\"" if all.key?(name)
      props = Labels.check(p['props'] || {})
      Builder.operation('New Label Type') { Labels.store(all.merge(name => props), name) }
      coordinates_info.merge('message' => "Type \"#{name}\" created.")
    end

    def delete_label_type(p)
      name = p['name'].to_s
      all = Labels.types
      raise ArgumentError, 'The last type cannot be deleted' if all.size < 2
      used = Labels.all.count { |g| g.get_attribute(Builder::DICT, 'type') == name }
      raise ArgumentError, "#{used} label(s) use this type. Give them another type first." if used > 0
      all.delete(name)
      Builder.operation('Delete Label Type') { Labels.store(all, all.keys.first) }
      coordinates_info.merge('message' => "Type \"#{name}\" deleted.")
    end

    def place_labels(p)
      store_label_type(p) if p['name']
      Sketchup.active_model.select_tool(Tools::PlaceLabel.new)
      coordinates_info.merge('quiet' => true)
    end

    def assign_label_type(p)
      labels = Sketchup.active_model.selection.select { |e| Labels.label?(e) }
      raise ArgumentError, 'Select one or more coordinate labels first' if labels.empty?
      store_label_type(p)
      Builder.operation('Change Label Type') do
        labels.each { |g| g.set_attribute(Builder::DICT, 'type', p['name']) }
        Labels.refresh(labels)
      end
      coordinates_info.merge('message' => "#{labels.size} label(s) changed to \"#{p['name']}\".")
    end

    def update_labels(_p)
      count = Builder.operation('Update Coordinate Labels') { Labels.refresh }
      { 'message' => "#{count} label(s) updated." }
    end

    def require_file(p)
      path = p['file'].to_s
      raise ArgumentError, 'Choose a file first' if path.empty?
      raise ArgumentError, "File not found: #{path}" unless File.file?(path)
      path
    end
  end
end
