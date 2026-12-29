# encoding: UTF-8
# frozen_string_literal: true

# Creates SketchUp geometry. Survey coordinates are metres; SketchUp uses inches.
require 'json'

module SiteSurveyTools
  module Builder
    DICT = 'SiteSurveyTools'.freeze
    M = 1.0 / 0.0254 # inches per metre

    module_function

    def model
      Sketchup.active_model
    end

    # --- survey origin -------------------------------------------------------

    def origin
      e = model.get_attribute(DICT, 'origin_e')
      n = model.get_attribute(DICT, 'origin_n')
      e && n ? [e, n] : nil
    end

    # Elevation (metres) of height 0 in the model.
    def origin_z
      model.get_attribute(DICT, 'origin_z') || 0.0
    end

    # Without z, the elevation stays as it is.
    def set_origin(e, n, z = nil)
      model.set_attribute(DICT, 'origin_z', z.to_f) if z
      model.set_attribute(DICT, 'origin_e', e.to_f)
      model.set_attribute(DICT, 'origin_n', n.to_f)
    end

    def clear_origin
      dict = model.attribute_dictionary(DICT)
      return unless dict
      dict.delete_key('origin_e')
      dict.delete_key('origin_n')
      dict.delete_key('origin_z')
      dict.delete_key('reference')
    end

    # Gives a point of the model (inches) its real-world easting, northing and,
    # if given, elevation.
    # The model stays where it is; the point is remembered.
    def set_coordinates_at(point, e, n, z = nil)
      set_origin(e - point.x.to_f / M, n - point.y.to_f / M, z && z - point.z.to_f / M)
      model.set_attribute(DICT, 'reference', JSON.generate([point.x.to_f, point.y.to_f, point.z.to_f]))
    end

    # The remembered point, or nil.
    def reference_point
      text = model.get_attribute(DICT, 'reference')
      text ? Geom::Point3d.new(*JSON.parse(text)) : nil
    end

    # Where a boundary without a start begins: at the point whose coordinates
    # were set, or else at the SketchUp origin.
    def start_point
      point = origin && reference_point
      point ? to_survey(point)[0, 2] : (origin || [0.0, 0.0])
    end

    FAR = 10_000.0 # metres; SketchUp's display starts to clip and flicker beyond

    # A warning if the entity is far from the SketchUp origin, or nil.
    def far_note(entity)
      c = entity.bounds.center
      distance = Math.hypot(c.x.to_f, c.y.to_f) / M
      return nil if distance < FAR
      format('Warning: this is %.0f km from the SketchUp origin, which can cause clipping. ' \
             'On the Coordinates tab, give a point near the SketchUp origin coordinates close to your site, then create it again.',
             distance / 1000.0)
    end

    # The first large coordinate imported becomes the origin. Small, local
    # coordinates are drawn where they are. So is anything read from the model
    # itself (in_place), however far away: it must stay on top of its source.
    def ensure_origin(point, in_place = false)
      return origin if origin
      far = !in_place && (point[0].abs > 1000 || point[1].abs > 1000)
      set_origin(far ? point[0].floor : 0.0, far ? point[1].floor : 0.0)
      origin
    end

    def to_model(e, n, z = origin_z)
      o = origin || [0.0, 0.0]
      Geom::Point3d.new((e - o[0]) * M, (n - o[1]) * M, (z - origin_z) * M)
    end

    def to_survey(pt)
      o = origin || [0.0, 0.0]
      [pt.x.to_f / M + o[0], pt.y.to_f / M + o[1], pt.z.to_f / M + origin_z]
    end

    # Model height in inches <=> elevation in metres.
    def height_of(elevation)
      (elevation - origin_z) * M
    end

    def elevation_of(height)
      height.to_f / M + origin_z
    end

    def operation(name)
      Looks.look_again
      model.start_operation(name, true)
      Units.settle
      result = yield
      model.commit_operation
      result
    rescue StandardError
      model.abort_operation
      raise
    end

    def tag(name, rgb)
      existing = model.layers[name]
      return existing if existing
      layer = model.layers.add(name)
      layer.color = Sketchup::Color.new(*rgb) if layer.respond_to?(:color=)
      layer
    end

    def material(name, rgb)
      existing = model.materials[name]
      return existing if existing
      mat = model.materials.add(name)
      mat.color = Sketchup::Color.new(*rgb)
      mat
    end

    # Clears a group to draw it again. A copy made in SketchUp shares its contents
    # with the original until it is made unique, so that comes first.
    def empty(group)
      group.make_unique
      group.entities.clear!
      group.entities
    end

    # --- property lines ------------------------------------------------------

    # boundary: { 'points' => [[e, n]], 'bulges' => [], 'closed' => bool, 'tie' => [[e, n]] }
    #           'in_place' => true when it was read from the model
    # options:  'labels', 'text_height' (m), 'elevation' (m), 'name'
    #           'group' => redraw inside this group, 'entities' => where to add it
    #           'look' => see Looks; otherwise that of the group, or for new lines
    def property_line(boundary, options = {})
      points = boundary['points']
      bulges = boundary['bulges']
      closed = boundary['closed']
      raise ArgumentError, 'Need at least 2 corners' if points.size < 2

      z = SurveyMath.field(options['elevation'], 'Elevation', origin_z) # blank: height 0 in the model
      # Where the line really is, when its group was turned or scaled.
      real = options['real'] || { 'points' => points, 'bulges' => bulges }
      perimeter = SurveyMath.perimeter(real['points'], real['bulges'], closed)
      area = closed ? SurveyMath.signed_area(real['points'], real['bulges']).abs : nil
      group = options['group']
      look = (options['look'] || (group ? Looks.of(group) : Looks.current)).dup
      # What the form says for this one line goes before its style.
      own = (look['own'] || {}).dup
      %w[area_as text_height].each { |k| own[k] = options[k] unless options[k].to_s.empty? }
      own['text_style'] = 'flat' unless own['text_height'].to_s.empty? # that is in metres
      options['labels'] == false ? own['text'] = false : own.delete('text') if options.key?('labels')
      look = look.merge('text' => (Looks.styles('lines')[look['lines_style']] || look)['text']) if options.key?('labels')
      own['face'] = options['face'] == true if options.key?('face')
      own['caption'] = options['caption'] if options['caption']
      own[options['labels_inside'] ? 'lot_corners' : 'corners'] = options['corners'] == true if options.key?('corners')
      own['bearings'] = options['bearings'] == true if options.key?('bearings')
      look = look.merge(own).merge('own' => own)
      # From here on, so that redrawing gives the same size.
      Looks.drawing_scale = Looks.drawing_scale(look) if Looks.on_paper?(look) && !Looks.scale_set?
      sized = Looks.in_metres(look)
      SurveyMath.field(sized['text_height'], 'Text height', 0.0) # refused before anything is changed
      usual = usual_height(perimeter)

      # Only the places of the texts are asked: nothing is drawn.
      write = lambda do |target, line|
        sized = Looks.in_metres(look) # for the scale that is drawn for now
        height = SurveyMath.field(sized['text_height'], 'Text height', 0.0)
        moved = Texts.match(Texts.read(line), within(points), closed)
        add_labels(target, points, bulges, closed, height > 0 ? height : usual, z + 0.02, text_options(options, real, sized, look, usual, line.name, moved)) if look['text']
        moved
      end
      if options['list']
        write.call(options['list'], group)
        return options['list']
      end

      ensure_origin(points.first, boundary['in_place'])
      layer = Looks.tag(look, 'line_tag', 'line_type')
      if group
        empty(group)
        group.layer = layer if options['retag']
      else
        group = (options['entities'] || model.active_entities).add_group
        group.layer = layer
      end
      Looks.store(group, look)
      group.set_attribute(DICT, 'laid', JSON.generate(options['real'] ? way_of(world_of(group)) : [1.0, 0.0, 0.0, 1.0]))
      group.name = options['name'].to_s.empty? ? 'Property Line' : options['name']
      ents = group.entities
      colour = Looks.paint(look['line_color'])
      dashed = Looks.dashed?(look, 'line_type')

      count = closed ? points.size : points.size - 1
      count.times do |i|
        a = points[i]
        b = points[(i + 1) % points.size]
        # Finer than SketchUp's own arcs, so that the area of a face comes close.
        pts = SurveyMath.segment_points(a, b, bulges[i] || 0.0, 2.0).map { |p| to_model(p[0], p[1], z) }
        # A cut at the very end of a side can leave next to nothing of it.
        pts = pts.each_with_object([]) { |p, out| out << p if out.empty? || out.last.distance(p).to_f > 0.002 }
        next if pts.size < 2
        edges = pts.size == 2 ? [ents.add_line(pts[0], pts[1])] : ents.add_curve(pts)
        edges.compact.each do |edge|
          edge.material = colour
          edge.layer = layer if dashed
        end
      end

      tie = boundary['tie'] || []
      tie.each_cons(2) do |a, b|
        line = ents.add_cline(to_model(a[0], a[1], z), to_model(b[0], b[1], z))
        line.stipple = '-.-' if line
      end
      points.each { |p| ents.add_cpoint(to_model(p[0], p[1], z)) } if look['marks']

      add_inside_face(ents) if closed && look['face']
      # Text at the height of a face would flicker, so it goes a little higher.
      Scales.each(ents, Looks.on_paper?(look)) do |target|
        moved = write.call(target, group)
        Texts.write(group, Texts.settled(moved, within(points)))
      end

      outline = SurveyMath.outline(points, bulges, closed).map do |p|
        q = to_model(p[0], p[1], z)
        [q.x.to_f, q.y.to_f, q.z.to_f]
      end
      group.set_attribute(DICT, 'kind', 'property_line')
      group.set_attribute(DICT, 'closed', closed)
      group.set_attribute(DICT, 'outline', JSON.generate(outline))
      corners = points.map do |p|
        q = to_model(p[0], p[1], z)
        [q.x.to_f, q.y.to_f, q.z.to_f]
      end
      group.set_attribute(DICT, 'boundary', JSON.generate({ 'points' => corners, 'bulges' => bulges }))
      group.set_attribute(DICT, 'area_m2', area) if area
      group.set_attribute(DICT, 'perimeter_m', perimeter)
      group
    end

    def text_options(options, real, sized, look, usual, name, moved)
      options.merge('real' => real, 'look' => sized, 'name_look' => Looks.in_metres(Looks.of_name(look)), 'usual' => usual, 'title' => options['title'] || name.upcase, 'moved' => moved)
    end

    # Survey places in metres within the model.
    def within(points)
      o = origin || [0.0, 0.0]
      points.map { |p| [p[0] - o[0], p[1] - o[1]] }
    end

    # Numbers the corners of a property line again. The block gets the corners and
    # bulges and returns them in the new order.
    def renumber(group, points = nil, bulges = nil)
      data = JSON.parse(group.get_attribute(DICT, 'boundary'))
      first = group.get_attribute(DICT, 'numbered_first') || JSON.generate(data)
      points, bulges = yield data['points'], data['bulges'] if block_given?
      now = JSON.generate({ 'points' => points, 'bulges' => bulges })
      group.set_attribute(DICT, 'boundary', now)
      Looks.redraw_line(group, Looks.of(group))
      # The first numbering, for Reset.
      now == first ? group.delete_attribute(DICT, 'numbered_first') : group.set_attribute(DICT, 'numbered_first', first)
    end

    OPEN_LINE = 'That property line is open: a side is missing. Right-click it and choose Close the Lot.'

    # Draws an open line anew with the sides that were missing.
    def close_line(group, points, bulges, closed = true)
      group.set_attribute(DICT, 'boundary', JSON.generate({ 'points' => points, 'bulges' => bulges }))
      group.set_attribute(DICT, 'closed', closed)
      group.delete_attribute(DICT, 'numbered_first')
      Looks.redraw_line(group, Looks.of(group))
    end

    # Corners in the opposite direction; corner 1 of a closed line stays.
    def reversed(points, bulges, closed)
      # One for every side: an open line can have a spare one at its end.
      count = closed ? points.size : points.size - 1
      turned = Array.new(count) { |i| -(bulges[count - 1 - i] || 0.0) }
      closed ? [[points[0]] + points.drop(1).reverse, turned] : [points.reverse, turned]
    end

    # How high automatic text is, before it is fitted to its side.
    def usual_height(perimeter)
      [[perimeter / 180.0, 0.15].max, 5.0].min
    end

    # A face between the lines, to read the area in Entity Info.
    def add_inside_face(ents)
      face = ents.add_face(ents.grep(Sketchup::Edge))
      face.reverse! if face && face.normal.z < 0
      face
    rescue ArgumentError # not flat, or lines that touch each other
      nil
    end

    # options: 'labels_inside' puts side labels inside the lot (so neighbouring
    # lots do not overlap) and omits corner numbers; 'title' prefixes the area.
    def add_labels(ents, points, bulges, closed, height, z, options = {})
      look = options['look'] || Looks.current
      inside = options['labels_inside']
      typed = SurveyMath.field(look['text_height'], 'Text height', 0.0) > 0
      own = ->(key) { SurveyMath.field(look[key], 'Text height', 0.0) }
      fit = !typed || look['fit'] == true
      add_side_labels(ents, points, bulges, closed, height, z, look, inside, fit, options) if look['bearings']
      number = own.call('corner_height')
      add_corner_numbers(ents, points, closed, number > 0 ? number : height, z, look, inside, -(options['turned'] || 0.0), options['moved']) if look[inside ? 'lot_corners' : 'corners']
      return unless closed
      look = options['name_look'] || look
      typed = own.call('text_height')
      fit = typed <= 0 || look['fit'] == true
      size = typed > 0 ? typed : (options['usual'] || height) * 1.4
      add_area(ents, points, bulges, size, z, look, caption_of(look, options['title'], inside), fit, options)
    end

    CAPTIONS = %w[both name area none].freeze

    # What stands in the middle: [name or nil, whether the area is shown]. Lots show
    # both and property lines the area, unless something was chosen.
    def caption_of(look, title, inside)
      area = look['area'] && look['area_as'] != 'none'
      case look['caption']
      when 'both' then [title, true]
      when 'name' then [title, false]
      when 'area' then [nil, true]
      when 'none' then [nil, false]
      else [inside ? title : nil, area]
      end
    end

    WIDE = 0.65 # width of a letter as part of the text height, measured in SketchUp
    WIDE_CAPITALS = 0.73

    # fit: make text smaller where it is longer than its side.
    def add_side_labels(ents, points, bulges, closed, height, z, look, inside, fit, options = {})
      real = options['real'] || { 'points' => points, 'bulges' => bulges }
      turns_left = SurveyMath.signed_area(points, bulges) >= 0
      usual = { 'outside' => 'outside', 'inside' => 'inside' }.fetch(look['bearing_side'], inside ? 'inside' : 'outside')
      moved = options['moved'] ? options['moved'][:sides] : {}
      count = closed ? points.size : points.size - 1
      count.times do |i|
        a = points[i]
        b = points[(i + 1) % points.size]
        bulge = bulges[i] || 0.0
        chord = SurveyMath.distance(a, b)
        next if chord < 1e-6
        az = SurveyMath.azimuth(a, b)
        curved = bulge.abs >= 1e-9
        from, to = [real['points'][i], real['points'][(i + 1) % points.size]]
        way = SurveyMath.azimuth(from, to)
        lines = ["#{SurveyMath.format_bearing(way)}   #{Units.number(SurveyMath.distance(from, to))}#{" #{Units.name}" unless look['length_units'] == false}"]
        mid = [(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0]
        if curved
          radius = SurveyMath.arc_radius(a, b, bulge)
          lines = ["R=#{Units.number(SurveyMath.arc_radius(from, to, real['bulges'][i]))}  L=#{Units.number(SurveyMath.segment_length(from, to, real['bulges'][i]))}", "CH #{lines[0]}"]
          seg = SurveyMath.segment_points(a, b, bulge, SurveyMath.sweep(bulge).abs * 45.0 / Math::PI)
          mid = seg[seg.size / 2]
        end
        longest = lines.map(&:length).max
        h = fit ? [height, [chord / (longest * WIDE), height * 0.4].max].min : height
        # Inside a curve, its ends bend towards the text: move in by as much.
        bend = 0.0
        if curved
          half = [longest * WIDE * h / 2.0 + h, radius].min
          bend = radius - Math.sqrt(radius * radius - half * half)
        end
        angle = (90.0 - az) % 360.0
        reads = (90.0 - way) % 360.0
        angle -= 180.0 if reads > 90.0 + 1e-6 && reads <= 270.0 + 1e-6
        # Outward is to the right of travel on a counter-clockwise boundary.
        outward = az + (turns_left ? 90.0 : -90.0)
        level = look['bearing_turn'] == 'level'
        angle = -(options['turned'] || 0.0) if level
        # How far outwards the first line of text is: outside, and inside.
        gaps = { 'outside' => 1, 'inside' => -1 }.map do |side, sign|
          gap = level ? level_gap(lines, h, outward + angle) + (lines.size - 1) * h * 0.8 * Math.cos((outward + angle) * Math::PI / 180.0) * sign : h * 1.1
          gap += bend if (turns_left == (sign > 0)) != (bulge > 0)
          [side, gap * sign]
        end.to_h
        text = moved[i] || {}
        at = text['off'] ? nil : (text['at'] || usual)
        off = at ? gaps[at] : text['off'].to_f
        along = text['along'].to_f
        way_along = SurveyMath.offset([0.0, 0.0], az, 1.0)
        way_out = SurveyMath.offset([0.0, 0.0], outward, 1.0)
        first = [0, 1].map { |k| mid[k] + way_along[k] * along * chord + way_out[k] * off }
        if ents.is_a?(Texts::List)
          ents.of = { key: ['side', i], mid: within([mid])[0], way: way_along, out: way_out, chord: chord, gaps: gaps, at: at || (off < 0 ? 'inside' : 'outside'), along: along }
        end
        if level
          a1 = angle * Math::PI / 180.0
          down = (lines.size - 1) / 2.0 * h * 1.6
          next lay_level(ents, lines, [first[0] + Math.sin(a1) * down, first[1] - Math.cos(a1) * down], h, z, angle, look)
        end
        lines.each_with_index do |line, k|
          out = SurveyMath.offset(first, outward, k * h * 1.6 * (off < 0 ? -1 : 1))
          add_label(ents, line, to_model(out[0], out[1], z), h, angle, look)
        end
      end
    end

    # How far the middle of a level text has to be from its line, to stay clear of it.
    def level_gap(lines, h, outward)
      wide = lines.map(&:length).max * WIDE * h
      high = h * (1 + (lines.size - 1) * 1.6)
      a = outward * Math::PI / 180.0
      Math.sin(a).abs * wide / 2.0 + Math.cos(a).abs * high / 2.0 + h * 0.6
    end

    # Lines of text below each other around a point, turned by angle degrees.
    def lay_level(ents, lines, middle, size, z, angle, look, step = 1.6)
      a = angle * Math::PI / 180.0
      lines.each_with_index do |line, i|
        up = ((lines.size - 1) / 2.0 - i) * size * step
        add_label(ents, line, to_model(middle[0] - Math.sin(a) * up, middle[1] + Math.cos(a) * up, z), size, angle, look)
      end
    end

    # Each number stands where the corner leaves most room: outside, or inside at
    # a corner that points inwards. Those of lots are always inside.
    def add_corner_numbers(ents, points, closed, height, z, look, inside = false, angle = 0.0, moved = nil)
      ccw = SurveyMath.signed_area(points, [0.0] * points.size) >= 0
      n = points.size
      points.each_with_index do |p, i|
        near = [closed || i > 0 ? points[i - 1] : nil, closed || i < n - 1 ? points[(i + 1) % n] : nil].compact
        ways = near.map { |q| [q, SurveyMath.distance(p, q)] }.reject { |_, d| d < 1e-9 }.map { |q, d| [(q[0] - p[0]) / d, (q[1] - p[1]) / d] }
        away = [-ways.inject(0.0) { |s, w| s + w[0] }, -ways.inject(0.0) { |s, w| s + w[1] }]
        length = Math.hypot(*away)
        # On a straight line, to its side.
        away, length = [[-ways[0][1], ways[0][0]], 1.0] if length < 0.05 && !ways.empty?
        length = 1.0 if length.zero?
        if inside && ways.size == 2
          turn = ways[0][0] * ways[1][1] - ways[0][1] * ways[1][0]
          away = away.map(&:-@) if (turn < 0) == ccw || turn.zero? # not where it points inwards already
        end
        by = by_of(moved && moved[:corners][i])
        ents.of = { key: ['corner', i], by: by } if ents.is_a?(Texts::List)
        at = [p[0] + away[0] / length * height * 1.5 + by[0], p[1] + away[1] / length * height * 1.5 + by[1]]
        add_label(ents, (i + 1).to_s, to_model(at[0], at[1], z), height, angle, look)
      end
    end

    def by_of(text)
      by = text && text['by']
      by.is_a?(Array) && by.size == 2 ? by.map(&:to_f) : [0.0, 0.0]
    end

    # caption: see caption_of
    def add_area(ents, points, bulges, size, z, look, caption, fit, options = {})
      title, with_area = caption
      lines = []
      lines << title if title
      if with_area
        size_text = area_text(real_area(points, bulges, options), look['area_as'] == 'none' ? nil : look['area_as'])
        # Without units a second number would only puzzle.
        size_text = size_text[/\A[\d.]+/] if look['area_units'] == false
        lines << "AREA = #{size_text}"
      end
      return if lines.empty?
      letters = lines.map(&:length).max * WIDE_CAPITALS
      by = by_of(options['moved'] && options['moved'][:name])
      ents.of = { key: ['name', 0], by: by } if ents.is_a?(Texts::List)
      if look['text_style'] == 'screen'
        middle, room = roomiest(points, bulges, letters / (lines.size * 1.8))
        return add_level_text(ents, lines, [[middle[0] + by[0], middle[1] + by[1]], room], z, look)
      end
      angle = name_angle(points, look, options)
      middle, room = roomiest(spun(points, points[0], -angle), bulges, letters / (lines.size * 1.8))
      middle = spun([middle], points[0], angle)[0]
      middle = [middle[0] + by[0], middle[1] + by[1]]
      size = [size, [room * 0.9 / letters, size * 0.3].max].min if fit
      lay_level(ents, lines, middle, size, z, angle, look, 1.8)
    end

    # Lots keep the area of their plan, so that it is the same as in the table.
    def real_area(points, bulges, options)
      real = options['labels_inside'] ? nil : options['real']
      SurveyMath.signed_area(*(real ? real.values_at('points', 'bulges') : [points, bulges])).abs
    end

    # Degrees by which the name is turned within its group.
    def name_angle(points, look, options)
      turned = options['turned'] || 0.0
      return -turned unless look['name_turn'] == 'side'
      a, b = points.each_index.map { |i| [points[i - 1], points[i]] }.max_by { |p, q| SurveyMath.distance(p, q).round(3) }
      angle = Math.atan2(b[1] - a[1], b[0] - a[0]) * 180.0 / Math::PI
      reads = (angle + turned) % 360.0
      reads > 90.0 + 1e-6 && reads <= 270.0 + 1e-6 ? angle - 180.0 : angle
    end

    # Points turned around another one.
    def spun(points, centre, degrees)
      return points if degrees.abs < 1e-9
      c = Math.cos(degrees * Math::PI / 180.0)
      s = Math.sin(degrees * Math::PI / 180.0)
      points.map do |p|
        x = p[0] - centre[0]
        y = p[1] - centre[1]
        [centre[0] + x * c - y * s, centre[1] + x * s + y * c]
      end
    end

    # --- lines whose group was turned or scaled with SketchUp's own tools

    # Corners and curves where they are in the model, in survey metres.
    def real_shape(data, place)
      flipped = (place.xaxis * place.yaxis) % place.zaxis < 0
      [data['points'].map { |p| to_survey(Geom::Point3d.new(*p).transform(place))[0, 2] },
       flipped ? data['bulges'].map { |b| -b } : data['bulges']]
    end

    # Direction and size of a place, without where it is.
    def way_of(place)
      a = place.to_a.map(&:to_f)
      scale = a[15].zero? ? 1.0 : a[15]
      [0, 1, 4, 5].map { |i| (a[i] / scale).round(6) + 0.0 }
    end

    def turn_of(place)
      way = way_of(place)
      Math.atan2(way[1], way[0]) * 180.0 / Math::PI
    end

    # Whether the texts of a line still tell its bearings and lengths. Lines of older
    # versions do not know how they were.
    def laid_right?(line)
      was = line.get_attribute(DICT, 'laid')
      was.nil? || JSON.parse(was).zip(way_of(world_of(line))).all? { |a, b| (a - b).abs < 1e-5 }
    end

    # The middle of the property counts, unless it is outside it, as in an L, or much
    # tighter than another place.
    CENTRED = 0.35

    # The place inside an outline with the most room for text of a shape (width by
    # height), and the width there.
    def roomiest(points, bulges, shape)
      line = SurveyMath.outline(points, bulges, true)
      x0, x1 = line.map { |p| p[0] }.minmax
      y0, y1 = line.map { |p| p[1] }.minmax
      room = lambda do |p|
        next 0.0 unless Tin.inside?(p, line)
        sides = spans(line, p, 0).map { |d| d * 2.0 }
        heights = spans(line, p, 1).map { |d| d * 2.0 }
        [sides.min, heights.min * shape].min
      end
      middle = centroid(line)
      best = (1..15).flat_map { |i| (1..15).map { |j| [x0 + (x1 - x0) * i / 16.0, y0 + (y1 - y0) * j / 16.0] } }.max_by(&room)
      best = middle if room.call(middle) > room.call(best) * CENTRED
      [best, room.call(best)]
    end

    # Distances from p to the outline, both ways along x (0) or y (1).
    def spans(line, p, axis)
      other = 1 - axis
      cuts = line.each_index.map do |i|
        a = line[i - 1]
        b = line[i]
        next if (a[other] > p[other]) == (b[other] > p[other])
        a[axis] + (b[axis] - a[axis]) * (p[other] - a[other]) / (b[other] - a[other]) - p[axis]
      end
      cuts = cuts.compact
      [cuts.select { |c| c > 0 }.min || 0.0, -(cuts.select { |c| c <= 0 }.max || 0.0)]
    end

    # An area in the units chosen for it. sq_m: metres in square metres.
    def area_text(sq_m, units = nil)
      feet = sq_m / 0.09290304
      case units
      when 'm2' then format('%.2f sq.m', sq_m)
      when 'ha' then format('%.4f ha', sq_m / 10_000.0)
      when 'ft2' then format('%.2f sq.ft', feet)
      when 'acre' then format('%.4f acres', feet / 43_560.0)
      when 'm2_ft2' then format('%.2f sq.m  (%.2f sq.ft)', sq_m, feet)
      else
        text = Units.area(sq_m)
        return feet >= 43_560 ? text + format('  (%.4f acres)', feet / 43_560.0) : text if Units.feet?
        sq_m >= 10_000 ? text + format('  (%.4f ha)', sq_m / 10_000.0) : text
      end
    end

    # The middle of an area. Counted from its first corner, since survey coordinates are
    # big. For corners that enclose nothing, their average.
    def centroid(points)
      x0, y0 = points[0]
      sum = [0.0, 0.0, 0.0]
      points.each_index do |i|
        a, b = [points[i - 1], points[i]].map { |p| [p[0] - x0, p[1] - y0] }
        turn = a[0] * b[1] - b[0] * a[1]
        sum = [sum[0] + turn, sum[1] + (a[0] + b[0]) * turn, sum[2] + (a[1] + b[1]) * turn]
      end
      return [0, 1].map { |k| points.inject(0.0) { |all, p| all + p[k] } / points.size } if sum[0].abs < 1e-6
      [x0 + sum[1] / (3 * sum[0]), y0 + sum[2] / (3 * sum[0])]
    end

    # Measured in SketchUp, as part of the font size: a letter, a space, and from line to line.
    LEVEL_LETTER = 0.54
    LEVEL_SPACE = 0.3
    LEVEL_LINE = 1.25

    # A text of SketchUp starts at its point and cannot be centred. So the point goes to
    # the left by half the width that the text has at the drawing scale, but it never
    # leaves the lot.
    def add_level_text(ents, lines, place, z, look)
      middle, room = place
      longest = lines.map(&:length).max
      centred = lines.map { |line| ' ' * ((longest - line.length) * LEVEL_LETTER / LEVEL_SPACE / 2.0).round + line }
      letter = SurveyMath.number(look['paper_height']) / Labels::CAPITALS * Looks.drawing_scale(look) / 1000.0
      if ents.is_a?(Texts::List)
        high = lines.size * LEVEL_LINE * letter
        return ents.all << { of: ents.of, at: within([middle])[0], size: letter, angle: 0.0, wide: longest * LEVEL_LETTER * letter, high: high }
      end
      left = [longest * LEVEL_LETTER * letter / 2.0, room * 0.45].min
      up = [(lines.size - 1) * LEVEL_LINE * letter / 2.0, room * 0.45].min
      add_screen_label(ents, centred.join("\n"), to_model(middle[0] - left, middle[1] + up, z), look)
    end

    # A text of SketchUp: one size at any zoom and drawing scale, and always level.
    def add_screen_label(ents, text, position, look)
      note = ents.add_text(text, position)
      size = Labels.points(SurveyMath.number(look['paper_height']))
      note.font = { name: look['font'], size: size, bold: look['bold'] == true } if Labels.fonts?
      note.material = Looks.paint(look['text_color'])
      note.layer = Looks.tag(look, 'text_tag')
    end

    # Flat 3D text centred on position, rotated by angle degrees.
    def add_label(ents, text, position, height_m, angle, look)
      return ents.add([text], [position.x.to_f / M, position.y.to_f / M], height_m, angle) if ents.is_a?(Texts::List)
      height_m /= Labels.capitals(ents, look['font'], look['bold'] == true) if look['text_style'] == 'paper'
      g = ents.add_group
      g.entities.add_3d_text(text, TextAlignLeft, look['font'], look['bold'] == true, false, height_m * M, 0.0, 0.0, true, 0.0)
      if g.entities.size.zero?
        g.erase!
        return
      end
      # Without its outline small text stays readable. The fill has the colour.
      g.entities.grep(Sketchup::Edge).each { |edge| edge.hidden = true }
      g.material = Looks.paint(look['text_color'])
      c = g.bounds.center
      move = Geom::Transformation.translation(Geom::Vector3d.new(position.x - c.x, position.y - c.y, position.z - c.z))
      turn = Geom::Transformation.rotation(position, Z_AXIS, angle * Math::PI / 180.0)
      g.transform!(turn * move)
      g.layer = Looks.tag(look, 'text_tag')
    end

    # --- toposolid -----------------------------------------------------------

    # points: [[e, n, z]] metres. boundary: optional [[e, n]].
    # options: 'thickness' (m), 'contour_interval' (m), 'major_every', 'name',
    #          'in_place' (true when the points were read from the model)
    def toposolid(points, boundary = nil, options = {})
      raise ArgumentError, 'Too many points (over 30000). Choose Light or Medium under Detail, which uses fewer of them.' if points.size > Detail::MOST
      thickness = SurveyMath.field(options['thickness'], 'Thickness', 1.0)
      thickness = 1.0 if thickness <= 0

      interval = SurveyMath.field(options['contour_interval'], 'Contour interval', 0.0)
      major = SurveyMath.field(options['major_every'], 'Major every', 5).to_i

      o = ensure_origin(points.first, options['in_place'])
      pts, tris = Tin.compact(*Tin.surface(points, boundary))
      local = pts.map { |e, n, z| [e - o[0], n - o[1], z - origin_z] }
      data = { 'points' => local, 'triangles' => tris, 'thickness' => thickness,
               'contour_interval' => interval, 'major_every' => major,
               'original' => { 'points' => local, 'triangles' => tris } }
      data['reduced'] = options['reduced'] if options['reduced']
      if boundary # the ground around it, for when the boundary grows
        data['around'] = points.reject { |q| Tin.inside?(q, boundary) }.map { |e, n, z| [e - o[0], n - o[1], z - origin_z] }
      end

      group = model.active_entities.add_group
      group.name = options['name'].to_s.empty? ? 'Toposolid' : options['name']
      group.layer = tag('Survey - Topo', [90, 140, 60])
      contour_group = render_topo(group, data)

      zs = pts.map { |p| p[2] }
      { 'group' => group, 'contours' => contour_group, 'points' => local.size,
        'triangles' => tris.size, 'min_z' => zs.min, 'max_z' => zs.max }
    end

    # A toposolid from a drawn outline. corners: [[x, y]] in metres from the
    # SketchUp origin. The block gives the height (metres in the model) at a place.
    def drawn_toposolid(corners, bulges, options = {}, &height)
      thickness = SurveyMath.field(options['thickness'], 'Thickness', 1.0)
      raise ArgumentError, 'Thickness must be more than 0' unless thickness > 0
      length = SurveyMath.field(options['segment'], 'Curve segment length')
      made = TopoEdit.flat(corners, bulges, length && length > 0 ? length : nil, &height)
      data = made.merge('thickness' => thickness,
                        'contour_interval' => SurveyMath.field(options['contour_interval'], 'Contour interval', 0.0),
                        'major_every' => SurveyMath.field(options['major_every'], 'Major every', 5).to_i, 'original' => made)
      group = model.active_entities.add_group
      group.name = options['name'].to_s.empty? ? 'Toposolid' : options['name']
      group.layer = tag('Survey - Topo', [90, 140, 60])
      render_topo(group, data)
      group
    end

    # Replaces the geometry of a toposolid group with the shape in data
    # (points in metres, in the group's own coordinates). Returns the contour group.
    # one_face: draws the flat underside as one face instead of in triangles.
    def render_topo(group, data, one_face = Detail.one_face?)
      return render_cut_topo(group, data, one_face) unless (data['voids'] || []).empty?
      pts = data['points']
      tris = data['triangles']
      base = pts.map { |p| p[2] }.min - data['thickness']
      top = pts.map { |p| Geom::Point3d.new(p[0] * M, p[1] * M, p[2] * M) }
      bottom = pts.map { |p| Geom::Point3d.new(p[0] * M, p[1] * M, base * M) }

      ents = empty(group)
      rim = Tin.rim_edges(tris)
      ring = one_face ? TopoEdit.rim_loop(tris) : nil
      ring = nil if ring && ring.size != rim.size # more than one outline
      mesh = Geom::PolygonMesh.new(pts.size * 2, tris.size * 2 + rim.size)
      # Adding each point once and using its number is much faster on big sites.
      t = top.map { |p| mesh.add_point(p) }
      u = bottom.map { |p| mesh.add_point(p) }
      tris.each do |a, b, c|
        mesh.add_polygon(t[a], t[b], t[c])
        mesh.add_polygon(u[a], u[c], u[b]) unless ring
      end
      rim.each { |a, b| mesh.add_polygon(t[a], u[a], u[b], t[b]) }
      grass = material('Survey Grass', [128, 160, 90])
      soil = material('Survey Soil', [140, 110, 80])
      add_mesh(ents, mesh, ring && grass)
      add_underside(ents, ring.map { |i| bottom[i] }) if ring

      ents.grep(Sketchup::Face).each do |face|
        up = face.normal.z > 0.001
        face.material = up ? grass : soil unless up && ring
      end
      ents.grep(Sketchup::Edge).each do |edge|
        faces = edge.faces
        return render_topo(group, data, false) if ring && faces.size != 2 # it did not close
        next unless faces.size == 2
        a = faces[0].normal.z
        b = faces[1].normal.z
        if (a > 0.001 && b > 0.001) || (a < -0.999 && b < -0.999)
          edge.soft = true
          edge.smooth = true
        end
      end

      group.set_attribute(DICT, 'kind', 'toposolid')
      group.set_attribute(DICT, 'thickness_m', data['thickness'])
      group.set_attribute(DICT, 'topo', JSON.generate(data))
      Labels.on_ground(group, data)
      replace_contours(group, data)
    end

    # Into empty entities. fill_from_mesh is some 20 times faster on big sites.
    def add_mesh(ents, mesh, paint = nil)
      made = paint ? ents.fill_from_mesh(mesh, true, 0, paint) : ents.fill_from_mesh(mesh, true, 0)
      return if made && ents.size > 0
      paint ? ents.add_faces_from_mesh(mesh, 0, paint) : ents.add_faces_from_mesh(mesh, 0)
    end

    # Closes ground with one flat face. render_topo checks that it did.
    def add_underside(ents, corners)
      face = ents.add_face(corners)
      face.reverse! if face && face.normal.z > 0
      face
    rescue ArgumentError
      nil
    end

    # The same for a toposolid with voids: the ground, less what they cut.
    def render_cut_topo(group, data, one_face = false)
      data, mesh = Voids.cut(group, data)
      points = mesh['points']
      # The underside lies below everything that is cut, so it is still whole.
      base = points.map { |p| p[2] }.min
      ring = one_face ? TopoEdit.rim_loop(data['triangles']) : nil
      ring = nil if ring && ring.size != Tin.rim_edges(data['triangles']).size
      flat = ring && mesh['triangles'].map { |t| t.all? { |v| points[v][2] - base < 1e-9 } }
      sheet = Geom::PolygonMesh.new(points.size, mesh['triangles'].size)
      number = points.map { |p| sheet.add_point(Geom::Point3d.new(p[0] * M, p[1] * M, p[2] * M)) }
      kind = {}
      place = ->(x, y, z) { [(x * 50).round, (y * 50).round, (z * 50).round] }
      mesh['triangles'].each_with_index do |t, i|
        next if t.map { |v| number[v] }.uniq.size < 3 || (flat && flat[i])
        sheet.add_polygon(t.map { |v| number[v] })
        kind[t.map { |v| place.call(*points[v].map { |c| c * M }) }.sort] = mesh['tags'][i]
      end
      ents = empty(group)
      add_mesh(ents, sheet)
      if ring
        o = data['points']
        add_underside(ents, ring.map { |i| Geom::Point3d.new(o[i][0] * M, o[i][1] * M, base * M) })
      end

      grass = material('Survey Grass', [128, 160, 90])
      soil = material('Survey Soil', [140, 110, 80])
      dug = material('Survey Excavation', [166, 132, 96])
      tags = {}
      ents.grep(Sketchup::Face).each do |face|
        corners = face.vertices.map(&:position).map { |p| place.call(p.x.to_f, p.y.to_f, p.z.to_f) }
        tag = kind.fetch(corners.sort) { face.normal.z > 0.001 ? :top : :side }
        tags[face.entityID] = tag
        face.material = { top: grass, side: soil }[tag] || dug
      end
      ents.grep(Sketchup::Edge).each do |edge|
        faces = edge.faces
        return render_cut_topo(group, data) if ring && faces.size != 2 # try it in triangles
        next unless faces.size == 2 && tags[faces[0].entityID] == tags[faces[1].entityID]
        m = faces[0].normal
        n = faces[1].normal
        next unless tags[faces[0].entityID] == :top || m.x * n.x + m.y * n.y + m.z * n.z > 0.99995
        edge.soft = true
        edge.smooth = true
      end

      group.set_attribute(DICT, 'kind', 'toposolid')
      group.set_attribute(DICT, 'thickness_m', data['thickness'])
      group.set_attribute(DICT, 'topo', JSON.generate(data))
      Labels.on_ground(group, data)
      top = mesh['triangles'].each_with_index.select { |_, i| mesh['tags'][i] == :top }.map(&:first)
      replace_contours(group, data, points, top)
    end

    # Group#manifold? is deprecated since SketchUp 2026.2.
    def solid?(group)
      definition = group.definition
      definition.respond_to?(:manifold?) ? definition.manifold? : group.manifold?
    end

    def contours_of(group)
      pid = group.get_attribute(DICT, 'contours_pid')
      found = pid && model.find_entity_by_persistent_id(pid)
      # A copied toposolid still points at the original's contours; leave those.
      mine = found && found.valid? && found.get_attribute(DICT, 'owner_pid') == group.persistent_id
      mine ? found : nil
    end

    # points and triangles: the surface left by the voids, if there are any.
    def replace_contours(group, data, points = data['points'], triangles = data['triangles'])
      old = contours_of(group)
      old.erase! if old
      interval = data['contour_interval'].to_f
      return nil if interval <= 0
      # Contours fall on round elevations, not round heights in the model.
      base = elevation_of(ORIGIN.transform(group.transformation).z)
      lines = Tin.contours(points.map { |x, y, z| [x, y, z + base] }, triangles, interval)
      return nil if lines.empty?
      every = Contours.every_of(data)

      contours = group.parent.entities.add_group
      contours.name = 'Contours'
      look = group.get_attribute(DICT, 'look') ? Looks.of(group) : Looks.current
      Looks.drawing_scale = Looks.drawing_scale(look) if Contours.wide?(look) && !Looks.scale_set?
      Looks.store(contours, look)
      contours.set_attribute(DICT, 'spacing', JSON.generate(Contours.spacing_of(data)))
      lift = 0.01 # metres, keeps lines visible above the surface
      at = ->(p) { Geom::Point3d.new(p[0] * M, p[1] * M, (p[2] - base + lift) * M) }
      list, thin = Contours.plan_all(lines, interval, every, look)
      contours.set_attribute(DICT, 'thin', thin) if thin
      told_apart = look['contour_labels'] == 'all' || every < 1 ? interval : interval * every
      list.each do |level, chains, main, made|
        sub = contours.entities.add_group
        sub.name = "Contour #{format('%.2f', level)}"
        sub.set_attribute(DICT, 'main', main)
        Contours.draw(sub, chains, made, look, main, &at)
        told = look['contour_labels'] == 'all' || (main && look['contour_labels'] == 'main')
        longest = told && chains.max_by(&:size)
        if longest
          # The ground uphill would hide half of the number. So it floats above its line,
          # but stays nearer to it than to the next line with a number.
          x, y, height = longest[longest.size / 2]
          sub.entities.add_text(format('%.2f', level), at.call([x, y, height + told_apart * 0.4]))
        end
        Looks.paint_contour(sub, look, main)
      end
      contours.transform!(group.transformation)
      contours.set_attribute(DICT, 'owner_pid', group.persistent_id)
      mark_place(contours, group)
      group.set_attribute(DICT, 'contours_pid', contours.persistent_id)
      contours
    end

    # The contours of one toposolid again, on the surface as it is after cutting.
    def redraw_contours(group, data = topo_data(group))
      (data['voids'] || []).empty? ? replace_contours(group, data) : render_topo(group, data)
      contours_of(group)
    end

    # Remembers where the toposolid was, to notice when it is moved.
    def mark_place(contours, group)
      contours.set_attribute(DICT, 'at', JSON.generate(group.transformation.to_a))
    end

    # Redraws the contours of every toposolid, after elevations changed.
    def refresh_contours
      # Chosen first: redrawing deletes the contours that were there.
      grounds = model.entities.grep(Sketchup::Group).select { |g| g.get_attribute(DICT, 'kind') == 'toposolid' && g.get_attribute(DICT, 'topo') }
      grounds.each { |group| redraw_contours(group) }
    end

    def topo_data(group)
      text = group.get_attribute(DICT, 'topo')
      raise ArgumentError, 'This toposolid has no editable points. Create it again.' unless text
      JSON.parse(text)
    end

    def selected_toposolid
      selected.find do |e|
        e.is_a?(Sketchup::Group) && e.get_attribute(DICT, 'kind') == 'toposolid'
      end
    end

    # --- reading the current selection --------------------------------------

    # All vertices and guide points in the selection (e.g. an imported DWG),
    # as survey [e, n, z].
    # With guides_only, just the guide points (at any height, including 0).
    def points_from_selection(skip_flat = false, guides_only = false)
      found = []
      # A property line selected for clipping is not ground.
      ground = selected.reject { |e| e.get_attribute(DICT, 'kind') == 'property_line' }
      walk(ground) do |entity, tr|
        next if guides_only && !entity.is_a?(Sketchup::ConstructionPoint)
        case entity
        when Sketchup::ComponentInstance # an empty block marking a point
          p = ORIGIN.transform(tr)
          found << p unless skip_flat && p.z.to_f.abs < 0.001
        when Sketchup::Edge
          ends = entity.vertices.map { |v| v.position.transform(tr) }
          next if skip_flat && ends.all? { |q| q.z.to_f.abs < 0.001 }
          found.concat(ends)
        when Sketchup::ConstructionPoint
          p = entity.position.transform(tr)
          found << p unless skip_flat && p.z.to_f.abs < 0.001
        end
      end
      if found.empty?
        what = guides_only ? 'guide points' : 'CAD points or contour lines'
        raise ArgumentError, "Select the #{what} first"
      end
      found.map { |p| to_survey(p) }
    end

    # Visits every entity, including those nested in groups and components.
    def walk(entities, tr = Geom::Transformation.new, &block)
      entities.each do |e|
        case e
        when Sketchup::Group
          walk(e.entities.to_a, tr * e.transformation, &block)
        when Sketchup::ComponentInstance
          inner = e.definition.entities.to_a
          if inner.any? { |i| i.is_a?(Sketchup::Edge) || i.is_a?(Sketchup::ConstructionPoint) ||
                              i.is_a?(Sketchup::Group) || i.is_a?(Sketchup::ComponentInstance) }
            walk(inner, tr * e.transformation, &block)
          else
            block.call(e, tr * e.transformation)
          end
        else
          block.call(e, tr)
        end
      end
    end

    # Boundary polygon [[e, n]] from a selected property line or face.
    def boundary_from_selection
      selected.each do |e|
        if (box = subdivision_box(e))
          sub = subdivision_in(box)
          plan = sub['plan']
          line = SurveyMath.outline(plan['points'], plan['bulges'], true)
          return line.map { |p| to_survey(plan_point(plan, p).transform(sub['transformation']))[0, 2] }
        end
        if e.is_a?(Sketchup::Group) && e.get_attribute(DICT, 'kind') == 'property_line'
          raise ArgumentError, OPEN_LINE unless e.get_attribute(DICT, 'closed')
          outline = JSON.parse(e.get_attribute(DICT, 'outline'))
          return outline.map { |p| to_survey(Geom::Point3d.new(*p).transform(world_of(e)))[0, 2] }
        end
        if e.is_a?(Sketchup::Face)
          return e.outer_loop.vertices.map { |v| to_survey(v.position)[0, 2] }
        end
      end
      nil
    end

    # The selected closed property line (or face) with its corners and curves,
    # as { 'points', 'bulges', 'elevation', 'entity', 'frame' }. The points are in
    # the group that holds it; frame leads from there to the model.
    def parcel_from_selection
      chosen.each do |e|
        raise ArgumentError, 'That is already subdivided' if subdivision_box(e) || lot_data(e)
        if e.is_a?(Sketchup::Group) && e.get_attribute(DICT, 'kind') == 'property_line'
          raise ArgumentError, OPEN_LINE unless e.get_attribute(DICT, 'closed')
          data = JSON.parse(e.get_attribute(DICT, 'boundary'))
          tr = local_of(e)
          corners = data['points'].map { |p| to_survey(Geom::Point3d.new(*p).transform(tr)) }
          mirrored = (tr.xaxis * tr.yaxis) % tr.zaxis < 0
          bulges = mirrored ? data['bulges'].map { |b| -b } : data['bulges']
          return { 'points' => corners.map { |p| p[0, 2] }, 'bulges' => bulges,
                   'elevation' => corners.first[2], 'entity' => e, 'frame' => frame_of(e) }
        end
        next unless e.is_a?(Sketchup::Face)
        corners = e.outer_loop.vertices.map { |v| to_survey(v.position) }
        return { 'points' => corners.map { |p| p[0, 2] }, 'bulges' => Array.new(corners.size, 0.0),
                 'elevation' => corners.first[2], 'entity' => nil, 'frame' => Geom::Transformation.new }
      end
      raise ArgumentError, 'Select a closed property line (or a face) to subdivide'
    end

    # --- places inside groups --------------------------------------------------
    #
    # Lots are inside the group of their subdivision. While that group is open for
    # editing, SketchUp reports positions in it as positions in the model, and the
    # place of the open group itself as nothing.

    def open_here?(entity)
      path = model.active_path
      !path.nil? && !path.empty? && entity.parent == path.last.definition
    end

    # The group directly around a line or lot, or nil at the top of the model.
    def around(entity)
      holder = entity.parent
      holder.is_a?(Sketchup::ComponentDefinition) ? holder.instances.find(&:valid?) : nil
    end

    # Leads from the group that holds an entity to the model.
    def frame_of(entity)
      return model.edit_transform if open_here?(entity)
      group = around(entity)
      group ? world_of(group) : Geom::Transformation.new
    end

    def world_of(entity)
      return entity.transformation if open_here?(entity)
      frame_of(entity) * entity.transformation
    end

    # The place of an entity within the group that holds it.
    def local_of(entity)
      open_here?(entity) ? model.edit_transform.inverse * entity.transformation : entity.transformation
    end

    # What is selected. Inside a property line or lot that is open, such as its face,
    # it is that line or lot.
    # What is selected, or what a tool of ours is editing: see Held.
    def selected
      list = model.selection.to_a # chosen meanwhile, such as in the Outliner
      list.empty? && @held && @held_in == model ? @held.select(&:valid?) : list
    end

    def hold
      return if @held && @held_in == model # one tool after the other
      @held = model.selection.to_a
      @held_in = model
      model.selection.clear
    end

    def let_go
      list = @held_in == model ? selected : []
      @held = @held_in = nil
      model.selection.add(list) if model.selection.empty? && !list.empty?
    end

    def select(list)
      return @held = list if @held && @held_in == model
      model.selection.clear
      model.selection.add(list)
    end

    def chosen
      list = selected.to_a
      path = model.active_path
      last = path && path.last
      last && last.get_attribute(DICT, 'kind') == 'property_line' && !list.empty? ? [last] : list
    end

    # Closes a property line or lot that is open, and selects it, or the subdivision
    # it is part of.
    def step_out
      path = model.active_path
      return if path.nil? || path.empty? || path.last.get_attribute(DICT, 'kind') != 'property_line'
      whole = path.find { |g| subdivision_box(g) } || path.last
      leave_groups
      select([whole])
    end

    # Closes groups that are open for editing, so that positions are plain again.
    def leave_groups
      return if model.active_path.nil?
      if model.respond_to?(:active_path=)
        model.active_path = nil # rubocop:disable SketchupSuggestions/Compatibility
      else
        10.times { model.active_path.nil? ? break : model.close_active }
      end
    end

    # --- subdivisions --------------------------------------------------------
    #
    # A subdivision is a group with its lots inside. The group keeps the plan:
    # { 'id', 'points' (metres in the group) and 'bulges' of the parcel, 'z' (its
    #   height, model inches), 'root', 'slices' (see Slices), 'options', 'original'
    #   (the undivided property line) }
    # and each lot its number: { 'id', 'index' }. A lot keeps its number for good,
    # so that a toposolid can follow it.
    #
    # Lots made before version 3 know the settings they were made with instead.
    # Those are read as slices, and stored as such with the next change.

    def lot_data(entity)
      text = entity.is_a?(Sketchup::Group) && entity.get_attribute(DICT, 'subdivision')
      text ? JSON.parse(text) : nil
    end

    # The entity itself if it is the group of a subdivision, or nil.
    def subdivision_box(entity)
      entity.is_a?(Sketchup::Group) && entity.get_attribute(DICT, 'kind') == 'subdivision' ? entity : nil
    end

    def lots_in(box)
      box.entities.grep(Sketchup::Group).select { |g| lot_data(g) }
    end

    def same_place?(a, b)
      a.to_a.zip(b.to_a).all? { |x, y| (x - y).abs < 1e-4 }
    end

    # The selected subdivision: its group, or a lot of it. Nothing else counts.
    def subdivision
      chosen.each do |e|
        lot = subdivision_box(e) ? lots_in(e).first : e
        return subdivision_of(lot) if lot && lot_data(lot)
      end
      nil
    end

    def subdivision_in(box)
      lot = lots_in(box).first
      lot || raise(ArgumentError, 'That subdivision has no lots left')
      subdivision_of(lot)
    end

    # { 'plan', 'lots' => { number => group }, 'box', 'transformation' (to the
    #   model), 'local' (within the box), 'entities', 'strays' }
    def subdivision_of(lot)
      world = world_of(lot)
      base = ORIGIN.transform(world)
      axes = [[1, 0, 0], [0, 1, 0], [0, 0, 1]].map { |a| Geom::Point3d.new(*a).transform(world) }
      if axes.any? { |p| (Math.sqrt((p.x - base.x)**2 + (p.y - base.y)**2 + (p.z - base.z)**2) - 1.0).abs > 1e-6 }
        raise ArgumentError, 'These lots have been scaled, so their areas no longer match. Subdivide again.'
      end
      data = lot_data(lot)
      box = around(lot)
      box = nil unless box && subdivision_box(box)
      entities = lot.parent.entities
      family = entities.to_a.select { |e| (d = lot_data(e)) && d['id'] == data['id'] }
      here = family.select { |e| same_place?(e.transformation, lot.transformation) }
      text = box && box.get_attribute(DICT, 'plan')
      plan = text ? JSON.parse(text) : old_plan(data)
      first = text ? 0 : 1 # lots used to count from 0
      { 'plan' => plan, 'lots' => here.map { |g| [lot_data(g)['index'] + first, g] }.to_h, 'box' => box, 'old' => text.nil?,
        'strays' => family.size - here.size, 'entities' => entities, 'transformation' => world, 'local' => local_of(lot) }
    end

    # The plan of lots from before version 3.
    def old_plan(data)
      corners = data['parcel']['points']
      points = corners.map { |p| [p[0] / M, p[1] / M] }
      pieces = Subdivide.split(points, data['parcel']['bulges'], data['options'].merge('areas' => data['areas']))
      Slices.from_lots(points, data['parcel']['bulges'], pieces)
            .merge('id' => data['id'], 'z' => corners[0][2], 'original' => data['original'],
                   'options' => data['options'].select { |k, _| %w[labels hide_original].include?(k) })
    end

    # A plan for the selected parcel, not divided yet.
    def new_plan(parcel)
      { 'id' => "#{Time.now.to_i}-#{rand(1_000_000_000)}", 'root' => 1, 'slices' => [], 'bulges' => parcel['bulges'],
        'points' => parcel['points'].map { |e, n| (q = to_model(e, n)) && [q.x.to_f / M, q.y.to_f / M] },
        'z' => height_of(parcel['elevation']).to_f, 'options' => { 'labels' => true, 'hide_original' => true },
        'original' => parcel['entity'] && parcel['entity'].persistent_id }
    end

    def plan_point(plan, p)
      Geom::Point3d.new(p[0] * M, p[1] * M, plan['z'])
    end

    # Draws a plan. sub: the subdivision as it was, or nil for a new one, which
    # goes into entities. Lots that did not change are left alone. Returns the
    # group. Belongs inside an operation, after leave_groups.
    def draw_plan(plan, sub, names = {}, entities = nil)
      lots, slices = Slices.evaluate(plan)
      sub = gather(sub) if sub
      Follow.renumber(sub['box']) if sub && sub['old'] && sub['box']
      box = sub ? sub['box'] : (entities || model.active_entities).add_group
      have = sub ? sub['lots'] : {}
      check_not_divided(box, have.reject { |id, g| lots[id] && same_outline?(g, lots[id], plan) }.values) if box && sub
      home = box ? box.entities : sub['entities']
      first = have.empty? ? look_of_parcel(plan) : nil
      used = lots.keys.map { |id| names[id] || (have[id] && have[id].valid? ? have[id].name : nil) }.compact
      lots.sort.each do |id, lot|
        next if (names[:without] || []).include?(id) # deleted, and still to be asked about
        group = have[id]
        name = names[id] || (group ? group.name : free_name(used))
        used << name
        unless group && group.name == name && same_outline?(group, lot, plan) && !names[:redraw]
          # A new lot looks like the one it was cut from, and the first ones like their
          # property line. What is there keeps its own look.
          cut = group.nil? && slices.find { |s| s['new'] == id }
          kin = group.nil? && ((cut && have[cut['of']]) || have.values.first)
          known = kin || group
          set = names[:redraw] || (known && known.get_attribute(DICT, 'look') ? {} : plan['options'])
          group = draw_lot(group, lot, name, plan, home, sub && sub['local'], kin ? Looks.of(kin) : (first unless group), set)
        end
        group.set_attribute(DICT, 'subdivision', JSON.generate({ 'id' => plan['id'], 'index' => id }))
      end
      have.reject { |id, _| lots[id] }.each_value(&:erase!)
      mark_box(box, plan.merge('slices' => slices)) if box
      box
    end

    # The hidden property line of a subdivision gets the outline its lots have now.
    def follow_plan(plan)
      line = parcel_line(plan)
      return unless line
      back = world_of(line).inverse
      turned = (back.xaxis * back.yaxis) % back.zaxis < 0
      close_line(line, plan['points'].map { |p| plan_point(plan, p).transform(back).to_a.map(&:to_f) }, turned ? plan['bulges'].map { |b| -b } : plan['bulges'])
    end

    def parcel_line(plan)
      line = plan['original'] && model.find_entity_by_persistent_id(plan['original'])
      line if line && line.valid?
    end

    # The style of the property line that is divided, for its lots. What was chosen for
    # the label of the line itself is not for them.
    def look_of_parcel(plan)
      line = parcel_line(plan)
      return unless line && line.get_attribute(DICT, 'look')
      look = Looks.of(line)
      own = look['own'] || {}
      look = look.merge('text' => true) if own['text'] == false
      look.merge('caption' => '', 'lot_corners' => false, 'own' => own.reject { |k, _| %w[caption corners lot_corners text].include?(k) })
    end

    # set: options that all lots get now; the others stay as each lot has them.
    def draw_lot(group, lot, name, plan, home, place, look = nil, set = plan['options'])
      fresh = group.nil?
      o = origin || [0.0, 0.0]
      group = property_line(
        { 'points' => lot['points'].map { |x, y| [x + o[0], y + o[1]] }, 'bulges' => lot['bulges'], 'closed' => true, 'tie' => [],
          'in_place' => true },
        { 'name' => name, 'title' => name.upcase, 'labels_inside' => true,
          'elevation' => elevation_of(plan['z']), 'group' => group, 'look' => look, 'entities' => home }.merge(set.select { |k, _| %w[labels face caption corners bearings].include?(k) })
      )
      group.transform!(place) if fresh && place
      group
    end

    def free_name(used)
      (1..10_000).each { |n| return "Lot #{n}" unless used.include?("Lot #{n}") }
    end

    # Whether a lot group already has this shape.
    def same_outline?(group, lot, plan)
      return false unless group.valid?
      data = JSON.parse(group.get_attribute(DICT, 'boundary'))
      want = lot['points'].map { |p| [p[0] * M, p[1] * M, plan['z']] }
      data['points'].size == want.size &&
        data['points'].flatten.zip(want.flatten).all? { |a, b| (a - b).abs < 1e-5 } &&
        data['bulges'].zip(lot['bulges']).all? { |a, b| (a - b).abs < 1e-7 }
    end

    # Gets a subdivision ready for a change: a copy no longer shares its lots, and
    # loose lots of older versions are put in a group. Returns it read again.
    def gather(sub)
      box = sub['box']
      if box
        return sub if box.definition.instances.size < 2
        box.make_unique
        return subdivision_in(box)
      end
      unless model.active_entities == sub['entities'] # only there can groups be made of what exists
        raise ArgumentError, 'Open the group that holds these lots first'
      end
      plan = sub['plan']
      lots = sub['lots']
      # Safe here: the lots are in the active entities, and keep their identity.
      box = model.active_entities.add_group(lots.values) # rubocop:disable SketchupSuggestions/AddGroup
      mark_box(box, plan)
      lots.each { |id, g| g.set_attribute(DICT, 'subdivision', JSON.generate({ 'id' => plan['id'], 'index' => id })) }
      subdivision_in(box)
    end

    def mark_box(box, plan)
      box.name = 'Subdivision' if box.name.to_s.empty?
      box.set_attribute(DICT, 'kind', 'subdivision')
      box.set_attribute(DICT, 'id', plan['id'])
      box.set_attribute(DICT, 'plan', JSON.generate(plan))
      plan['original'] ? box.set_attribute(DICT, 'original', plan['original']) : box.delete_attribute(DICT, 'original')
    end

    # Gives a copied subdivision a number of its own. Its parcel is drawn anew when
    # it is removed, since the hidden line belongs to the other one.
    def own_id(box)
      box.make_unique
      sub = subdivision_in(box)
      plan = sub['plan'].merge('id' => "#{Time.now.to_i}-#{rand(1_000_000_000)}")
      plan['original'] = -1 if plan['original']
      sub['lots'].each { |id, g| g.set_attribute(DICT, 'subdivision', JSON.generate({ 'id' => plan['id'], 'index' => id })) }
      mark_box(box, plan)
    end

    # Lots that were themselves subdivided, in version 2, cannot change
    # underneath their parts.
    def check_not_divided(box, lots)
      pids = box.entities.to_a.map { |e| subdivision_box(e) && e.get_attribute(DICT, 'original') }.compact
      lot = lots.find { |l| l.valid? && pids.include?(l.persistent_id) }
      return unless lot
      raise ArgumentError, "#{lot.name} has a subdivision of its own. Remove that one first."
    end

    # The selected edges, or those around the selected face.
    def boundary_edges
      edges = model.selection.grep(Sketchup::Edge)
      return edges unless edges.empty?
      faces = model.selection.grep(Sketchup::Face)
      faces.size == 1 ? faces[0].outer_loop.edges : []
    end

    # Orders the selected edges into one boundary, keeping arcs as arcs. close
    # joins the two ends of an open one with a straight side.
    def boundary_from_edges(close = false)
      edges = boundary_edges
      raise ArgumentError, 'Select the boundary edges or its face first (not a group)' if edges.empty?
      links = Hash.new { |h, k| h[k] = [] }
      edges.each { |e| e.vertices.each { |v| links[v] << e } }
      if links.values.any? { |l| l.size > 2 }
        raise ArgumentError, 'The selected edges branch. Select a single path or loop.'
      end

      ends = links.keys.select { |v| links[v].size == 1 }
      vertex = ends.first || edges.first.start
      path = [vertex]
      used = []
      loop do
        edge = links[vertex].find { |e| !used.include?(e.entityID) }
        break unless edge
        used << edge.entityID
        vertex = edge.other_vertex(vertex)
        path << vertex
      end
      raise ArgumentError, 'The selected edges are not all connected' if used.size != edges.size

      closed = ends.empty?
      steps = path.each_cons(2).map { |a, b| [a, b, a.common_edge(b)] }
      arc_of = lambda do |edge|
        c = edge.curve
        c.is_a?(Sketchup::ArcCurve) && (c.end_angle - c.start_angle).abs < 2 * Math::PI - 0.01 ? c : nil
      end
      # Start a closed loop at a corner so no arc is split in two.
      if closed
        at = (0...steps.size).find do |i|
          prev = arc_of.call(steps[i - 1][2])
          prev.nil? || prev != arc_of.call(steps[i][2])
        end
        steps = steps.rotate(at) if at
      end

      points = []
      bulges = []
      i = 0
      while i < steps.size
        curve = arc_of.call(steps[i][2])
        j = i
        j += 1 while curve && j + 1 < steps.size && arc_of.call(steps[j + 1][2]) == curve
        a = to_survey(steps[i][0].position)[0, 2]
        b = to_survey(steps[j][1].position)[0, 2]
        bulge = 0.0
        if curve && j > i
          mid = to_survey(steps[(i + j + 1) / 2][0].position)[0, 2]
          bulge = bulge_through(a, mid, b)
        end
        points << a
        bulges << bulge
        i = j + 1
      end
      points << to_survey(steps.last[1].position)[0, 2] unless closed
      gap = closed ? 0.0 : SurveyMath.distance(points.first, points.last)
      if close && !closed && points.size > 2
        gap < 0.001 ? points.pop : bulges << 0.0
        closed = true
        note = format('The last side, %.2f m, was added to close it.', gap) if gap >= 0.001
      end
      { 'points' => points, 'bulges' => bulges, 'closed' => closed, 'tie' => [], 'in_place' => true, 'gap' => gap, 'note' => note }
    end

    # Bulge of the arc from a to b passing through m (inscribed angle theorem).
    def bulge_through(a, m, b)
      v1 = [a[0] - m[0], a[1] - m[1]]
      v2 = [b[0] - m[0], b[1] - m[1]]
      cross = v1[0] * v2[1] - v1[1] * v2[0]
      dot = v1[0] * v2[0] + v1[1] * v2[1]
      inscribed = Math.atan2(cross.abs, dot)
      sweep = 2.0 * (Math::PI - inscribed)
      # A left-turning path has m on the right of the chord, giving cross < 0.
      (cross < 0 ? 1.0 : -1.0) * Math.tan(sweep / 4.0)
    end
  end
end
