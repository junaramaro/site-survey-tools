# encoding: UTF-8
# frozen_string_literal: true

# Editing the points of a toposolid. Pure Ruby; coordinates are metres.
# data: { 'points' => [[x, y, z]], 'triangles' => [[a, b, c]],
#         'lines' => [[a, b]] (creases that stay triangle edges),
#         'sketch' => { 'points' => [[x, y]], 'bulges' } (the outline as drawn),
#         'original' => { 'points', 'triangles', 'lines' }, ...settings }
# Every method returns new data and leaves the input unchanged.
module SiteSurveyTools
  module TopoEdit
    MIN_GAP = 0.05 # closest a new point may be to another point or the edge

    module_function

    # Outline of the surface as point indices, counter-clockwise.
    def rim_loop(triangles)
      nxt = {}
      Tin.rim_edges(triangles).each { |a, b| nxt[a] = b }
      loops = []
      until nxt.empty?
        start = nxt.keys.first
        ring = []
        at = start
        while nxt.key?(at)
          ring << at
          at = nxt.delete(at)
        end
        loops << ring
      end
      loops.max_by(&:size)
    end

    # Share of a move felt at distance d with soft radius r (1 at the point, 0 at r).
    def weight(d, r)
      return 0.0 if r <= 0 || d >= r
      t = d / r
      (1.0 - t * t)**2
    end

    # Sets the height of one point. Points within the soft radius follow partway.
    def move(data, index, z, radius = 0.0)
      target = data['points'][index]
      dz = z - target[2]
      points = data['points'].each_with_index.map do |p, i|
        w = i == index ? 1.0 : weight(Math.hypot(p[0] - target[0], p[1] - target[1]), radius.to_f)
        w > 0 ? [p[0], p[1], p[2] + dz * w] : p
      end
      data.merge('points' => points)
    end

    # Sets several heights at once. heights is { index => z }. Other points within
    # the soft radius follow the nearest edited point.
    def set_heights(data, heights, radius = 0.0)
      old = data['points']
      moves = heights.map { |i, z| [old[i], z - old[i][2]] }
      points = old.each_with_index.map do |p, i|
        next [p[0], p[1], heights[i]] if heights.key?(i)
        w, dz = moves.map { |s, d| [weight(Math.hypot(p[0] - s[0], p[1] - s[1]), radius.to_f), d] }
                     .max_by(&:first)
        w && w > 0 ? [p[0], p[1], p[2] + dz * w] : p
      end
      data.merge('points' => points)
    end

    # Moves a point in plan. An edge point takes the outline with it.
    # Returns [data, new_index].
    def relocate(data, index, x, y)
      points = data['points']
      moved = [x, y, points[index][2]]
      ring = rim_loop(data['triangles'])
      others = points.each_with_index.reject { |_, i| i == index }.map(&:first)
      if others.any? { |p| Math.hypot(p[0] - x, p[1] - y) < MIN_GAP }
        raise ArgumentError, 'There is already a point there'
      end
      outline = ring.map { |i| i == index ? moved : points[i] }
      inner = ((0...points.size).to_a - ring).map { |i| i == index ? moved : points[i] }
      if ring.include?(index)
        raise ArgumentError, 'That would make the outline cross itself' if crossed?(outline)
        if inner.any? { |p| !Tin.inside?(p, outline) }
          raise ArgumentError, 'That would leave other points outside the outline'
        end
      elsif !Tin.inside?([x, y], outline) ||
            outline.each_with_index.any? { |a, i| to_segment(x, y, outline[i - 1], a) < MIN_GAP }
        raise ArgumentError, 'An inside point must stay inside the outline'
      end
      lines = line_ends(data).map { |l| l.map { |p| p.equal?(points[index]) ? moved : p } }
      raise ArgumentError, 'A split line would cross another one or leave the ground' if !lines.empty? && tangled?(lines, outline, moved)
      with_index(rebuild(data, outline, inner, lines), moved)
    end

    def crossed?(outline)
      side = ->(p, q, r) { (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]) <=> 0 }
      n = outline.size
      (0...n).any? do |i|
        a = outline[i]
        b = outline[(i + 1) % n]
        (i + 2...n).any? do |j|
          c = outline[j]
          d = outline[(j + 1) % n]
          side.call(a, b, c) * side.call(a, b, d) < 0 && side.call(c, d, a) * side.call(c, d, b) < 0
        end
      end
    end

    # Adds a point inside the outline or on its edge, on the surface unless z is given.
    # Returns [data, index_of_new_point].
    def add(data, x, y, z = nil)
      points = data['points']
      ring = rim_loop(data['triangles'])
      outline = ring.map { |i| points[i] }
      side = outline.each_index.min_by { |i| to_segment(x, y, outline[i - 1], outline[i]) }
      on_edge = to_segment(x, y, outline[side - 1], outline[side]) < MIN_GAP
      raise ArgumentError, 'That is outside the toposolid. Click on the ground itself.' unless on_edge || Tin.inside?([x, y], outline)
      if on_edge
        a = outline[side - 1]
        b = outline[side]
        x, y, = onto([x, y], a, b)
        on_side = a[2] + (b[2] - a[2]) * SurveyMath.distance(a, [x, y]) / SurveyMath.distance(a, b)
      end
      if points.any? { |p| Math.hypot(p[0] - x, p[1] - y) < MIN_GAP }
        raise ArgumentError, 'There is already a point there'
      end
      z ||= on_edge ? on_side : Tin.elevation_at(x, y, points, data['triangles'])
      added = [x, y, z]
      inner = (0...points.size).to_a - ring
      if on_edge # one more point on that side; the outline keeps its shape
        outline = side.zero? ? outline + [added] : outline[0...side] + [added] + outline[side..-1]
        return with_index(rebuild(data, outline, inner.map { |i| points[i] }), added)
      end
      with_index(rebuild(data, outline, inner.map { |i| points[i] } + [added]), added)
    end

    def with_index(data, point)
      index = data['points'].index(point)
      raise ArgumentError, 'The surface cannot be built with a point there' unless index
      [data, index]
    end

    def delete(data, index)
      points = data['points']
      ring = rim_loop(data['triangles'])
      if ring.include?(index)
        raise ArgumentError, 'Edge points shape the outline and cannot be deleted. Move them instead.'
      end
      inner = (0...points.size).to_a - ring - [index]
      lines = line_ends(data).reject { |l| l.any? { |p| p.equal?(points[index]) } }
      rebuild(data, ring.map { |i| points[i] }, inner.map { |i| points[i] }, lines)
    end

    # Whether there is something to reset.
    def reshaped?(data)
      first = data['original']
      !first.nil? && (data['points'] != first['points'] || (data['lines'] || []) != (first['lines'] || []) || data['sketch'] != first['sketch'])
    end

    def reset(data)
      original = data['original']
      raise ArgumentError, 'The original shape was not saved' unless original
      data.merge('points' => original['points'], 'triangles' => original['triangles'],
                 'lines' => original['lines'] || [], 'sketch' => original['sketch'])
    end

    # The creases as pairs of points.
    def line_ends(data)
      (data['lines'] || []).map { |a, b| [data['points'][a], data['points'][b]] }
    end

    # rim, inner: points. lines: pairs of those same points.
    def rebuild(data, rim, inner, lines = line_ends(data))
      number = {}
      (rim + inner).each_with_index { |p, i| number[[p[0], p[1]]] ||= i }
      pairs = lines.map { |l| l.map { |p| number[[p[0], p[1]]] } }.select { |a, b| a && b && a != b }
      pairs = pairs.flat_map { |a, b| through(rim + inner, a, b) }.map(&:sort).uniq
      points, triangles = Tin.compact(*Tin.conform(rim.dup, inner, nil, pairs))
      place = {}
      points.each_with_index { |p, i| place[[p[0], p[1]]] ||= i }
      sides = {}
      triangles.each { |a, b, c| [[a, b], [b, c], [c, a]].each { |e| sides[e.minmax] = true } }
      all = rim + inner
      kept = pairs.map { |l| l.map { |i| place[[all[i][0], all[i][1]]] } }
      kept = kept.select { |a, b| a && b && sides[[a, b].minmax] }
      data.merge('points' => points, 'triangles' => triangles, 'lines' => kept)
    end

    # Divides line a-b at every point that lies on it.
    def through(points, a, b)
      p = points[a]
      q = points[b]
      xs = [p[0], q[0]].minmax
      ys = [p[1], q[1]].minmax
      on = points.each_index.select do |i|
        r = points[i]
        i != a && i != b && r[0] > xs[0] - MIN_GAP && r[0] < xs[1] + MIN_GAP && r[1] > ys[0] - MIN_GAP && r[1] < ys[1] + MIN_GAP &&
          to_segment(r[0], r[1], p, q) < MIN_GAP
      end
      [a, *on.sort_by { |i| SurveyMath.distance(points[i], p) }, b].each_cons(2).to_a
    end

    # Whether a crease or side that ends in p crosses another one.
    def tangled?(lines, rim, p)
      sides = rim.each_index.map { |i| [rim[i - 1], rim[i]] }
      own, rest = (lines + sides).partition { |l| l.any? { |q| q.equal?(p) } }
      own.any? do |a, b|
        rest.any? { |c, d| [a, b].none? { |e| e.equal?(c) || e.equal?(d) } && crossing(a, b, c, d) }
      end
    end

    # --- creases -------------------------------------------------------------------

    # Draws a path of [x, y] into the ground as creases. The block gives the height
    # at a place: it gets x, y and the present height. Parts outside the ground are
    # left out. Returns data.
    def add_path(data, path, closed = false)
      path = floats(path)
      old = data['points'].map(&:dup)
      surface = [data['points'], data['triangles']]
      ring = rim_loop(data['triangles'])
      work = { points: old, ring: ring.dup, lines: (data['lines'] || []).map(&:dup), hit: {} }
      steps = path.each_cons(2).to_a
      steps << [path.last, path.first] if closed && path.size > 2
      raise ArgumentError, 'Draw at least two points' if steps.empty?
      made = 0
      steps.each { |a, b| made += crease(work, a, b) }
      raise ArgumentError, 'Draw the line on the toposolid' if made.zero?
      work[:hit].each_key do |i|
        p = old[i]
        base = p[2] || Tin.elevation_at(p[0], p[1], *surface)
        old[i] = [p[0], p[1], (yield p[0], p[1], base)]
      end
      # Points put on a side without being on the line keep the present height.
      old.each_with_index { |p, i| old[i] = [p[0], p[1], Tin.elevation_at(p[0], p[1], *surface)] if p[2].nil? }
      rim = work[:ring].map { |i| old[i] }
      inner = ((0...old.size).to_a - work[:ring]).map { |i| old[i] }
      rebuild(data, rim, inner, work[:lines].uniq.map { |a, b| [old[a], old[b]] })
    end

    def floats(points)
      points.map { |p| p.map(&:to_f) }
    end

    # Adds one straight stretch. Returns how many pieces of it lie on the ground.
    def crease(work, a, b)
      length = SurveyMath.distance(a, b)
      return 0 if length < 1e-6
      points = work[:points]
      stops = [[0.0, a], [1.0, b]]
      ring = work[:ring]
      (ring.each_index.map { |i| [ring[i - 1], ring[i]] } + work[:lines]).each do |i, j|
        t = crossing(a, b, points[i], points[j])
        stops << [t, [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]] if t
      end
      points.each do |p|
        next if to_segment(p[0], p[1], a, b) > MIN_GAP
        t = ((p[0] - a[0]) * (b[0] - a[0]) + (p[1] - a[1]) * (b[1] - a[1])) / (length * length)
        stops << [t, [p[0], p[1]]]
      end
      stops = stops.select { |t, _| t > -1e-9 - MIN_GAP / length && t < 1 + 1e-9 + MIN_GAP / length }.sort_by(&:first)
      outline = ring.map { |i| points[i] }
      made = 0
      stops.each_cons(2) do |(_, p), (_, q)|
        next if SurveyMath.distance(p, q) < 1e-6
        middle = [(p[0] + q[0]) / 2.0, (p[1] + q[1]) / 2.0]
        next unless Tin.inside?(middle, outline) || outline.each_with_index.any? { |c, i| to_segment(middle[0], middle[1], outline[i - 1], c) < MIN_GAP }
        i = node(work, p)
        j = node(work, q)
        next if i.nil? || j.nil?
        work[:hit][i] = work[:hit][j] = true
        next if i == j
        work[:lines] << [i, j].minmax unless side_of_ring?(work[:ring], i, j)
        made += 1
      end
      made
    end

    def side_of_ring?(ring, i, j)
      a = ring.index(i)
      b = ring.index(j)
      a && b && [1, ring.size - 1].include?((a - b).abs)
    end

    # Number of the point at a place, made if there is none yet. New points on a
    # side or on a crease divide it.
    def node(work, p)
      points = work[:points]
      near = points.each_index.min_by { |i| SurveyMath.distance(points[i], p) }
      return near if SurveyMath.distance(points[near], p) < MIN_GAP
      ring = work[:ring]
      side = ring.each_index.min_by { |i| to_segment(p[0], p[1], points[ring[i - 1]], points[ring[i]]) }
      if to_segment(p[0], p[1], points[ring[side - 1]], points[ring[side]]) < MIN_GAP
        points << onto(p, points[ring[side - 1]], points[ring[side]])
        ring.insert(side.zero? ? ring.size : side, points.size - 1)
        return points.size - 1
      end
      return nil unless Tin.inside?(p, ring.map { |i| points[i] })
      line = work[:lines].find { |i, j| to_segment(p[0], p[1], points[i], points[j]) < MIN_GAP }
      points << (line ? onto(p, points[line[0]], points[line[1]]) : [p[0], p[1], nil])
      if line
        work[:lines].delete(line)
        work[:lines] << [line[0], points.size - 1] << [line[1], points.size - 1]
      end
      points.size - 1
    end

    # The place on segment a-b nearest to p. Its height follows later.
    def onto(p, a, b)
      dx = b[0] - a[0]
      dy = b[1] - a[1]
      t = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / (dx * dx + dy * dy)
      [a[0] + dx * t, a[1] + dy * t, nil]
    end

    # How far along a-b it is crossed by c-d, or nil.
    def crossing(a, b, c, d)
      rx = b[0] - a[0]
      ry = b[1] - a[1]
      sx = d[0] - c[0]
      sy = d[1] - c[1]
      cross = rx * sy - ry * sx
      return nil if cross.abs < 1e-12
      t = ((c[0] - a[0]) * sy - (c[1] - a[1]) * sx) / cross
      u = ((c[0] - a[0]) * ry - (c[1] - a[1]) * rx) / cross
      t >= 0 && t <= 1 && u >= 0 && u <= 1 ? t : nil
    end

    # Gives every point inside a closed path the height from the block.
    def set_inside(data, path)
      points = data['points'].map do |p|
        Tin.inside?(p, path) ? [p[0], p[1], (yield p[0], p[1], p[2])] : p
      end
      data.merge('points' => points)
    end

    # Slopes the whole ground along a-b from height z0 to z1. tilt keeps its
    # present shape on top of the slope.
    def slope(data, a, b, z0, z1, tilt = false)
      length2 = (b[0] - a[0])**2 + (b[1] - a[1])**2
      raise ArgumentError, 'Click two different points' if length2 < 1e-6
      along = ->(p) { ((p[0] - a[0]) * (b[0] - a[0]) + (p[1] - a[1]) * (b[1] - a[1])) / length2 }
      at_a = Tin.elevation_at(a[0], a[1], data['points'], data['triangles'])
      at_b = Tin.elevation_at(b[0], b[1], data['points'], data['triangles'])
      points = data['points'].map do |p|
        t = along.call(p)
        z = z0 + (z1 - z0) * t
        [p[0], p[1], tilt ? p[2] + z - (at_a + (at_b - at_a) * t) : z]
      end
      data.merge('points' => points)
    end

    # --- outline -------------------------------------------------------------------

    # The outline as drawn, or read back from the ground.
    def sketch_of(data)
      ring = rim_loop(data['triangles']).map { |i| data['points'][i][0, 2] }
      return data['sketch'] if data['sketch'] && follows?(ring, data['sketch'])
      corners = ring.each_index.reject do |i|
        a = ring[i - 1]
        c = ring[(i + 1) % ring.size]
        to_segment(ring[i][0], ring[i][1], a, c) < 0.002
      end
      { 'points' => corners.map { |i| ring[i] }, 'bulges' => [0.0] * corners.size }
    end

    # Whether the rim is still the one that was drawn, or was changed point by point.
    def follows?(ring, sketch)
      corners = sketch['points']
      line = corners.each_index.flat_map do |i|
        SurveyMath.segment_points(corners[i], corners[(i + 1) % corners.size], sketch['bulges'][i], 0.5)
      end
      corners.all? { |c| ring.any? { |p| SurveyMath.distance(p, c) < 0.002 } } &&
        ring.all? { |p| line.each_with_index.any? { |c, i| to_segment(p[0], p[1], line[i - 1], c) < 0.002 } }
    end

    # Gives the ground another outline. Ground that stays keeps its shape; new
    # ground continues at the height of what is nearest.
    def reshape(data, corners, bulges)
      corners = floats(corners)
      length = (data['sketch'] || {})['segment']
      path = SurveyMath.outline(corners, bulges, true, length)
      check_outline(path)
      if SurveyMath.signed_area(path, [0.0] * path.size) < 0
        path = path.reverse
      end
      points = data['points']
      ring = rim_loop(data['triangles']).map { |i| points[i] }
      around = (data['around'] || []).reject { |p| Tin.inside?(p, ring) }
      height = height_around(points, data['triangles'], ring, around)
      inside, outside, cuts = cut_creases(line_ends(data) + (data['around_lines'] || []), path)
      known = points + around
      crossed = edges_across(data, path, ring, known.size)
      rim = []
      path.each_with_index do |a, i|
        b = path[(i + 1) % path.size]
        rim << [a[0], a[1], height.call(a)]
        # Points that were on this side already stay, with their heights. Where it
        # cuts a crease or the slopes of the ground it gets a point as well.
        on = cuts[i] + known.select { |p| to_segment(p[0], p[1], a, b) < 0.002 }
        on += crossed[i].map { |p| [p[0], p[1], height.call(p)] }
        placed = []
        on.each do |p|
          next if [a, b, *placed].any? { |q| SurveyMath.distance(p, q) < MIN_GAP }
          placed << p
        end
        rim.concat(placed.sort_by { |p| SurveyMath.distance(p, a) })
      end
      taken = {}
      rim.each { |p| taken[p] = true }
      inner = known.select do |p|
        !taken[p] && Tin.inside?(p, path) && path.each_with_index.all? { |c, i| to_segment(p[0], p[1], path[i - 1], c) >= MIN_GAP }
      end
      # Ground that falls outside is remembered, so that it can come back.
      left = known.reject { |p| taken[p] || Tin.inside?(p, path) }
      rebuild(data, rim, inner, inside).merge('sketch' => { 'points' => corners, 'bulges' => bulges, 'segment' => length },
                                              'around' => left, 'around_lines' => outside)
    end

    # Divides creases where they cross a closed path. Returns the pieces inside,
    # those outside, and the crossings on each side.
    def cut_creases(creases, path)
      cuts = Array.new(path.size) { [] }
      inside = []
      outside = []
      creases.each do |p, q|
        length = SurveyMath.distance(p, q)
        stops = [[0.0, p], [1.0, q]]
        path.each_with_index do |a, i|
          b = path[(i + 1) % path.size]
          t = crossing(p, q, a, b)
          next if t.nil? || t * length < MIN_GAP || (1 - t) * length < MIN_GAP
          x = (0..2).map { |k| p[k] + (q[k] - p[k]) * t }
          corner = [a, b].find { |c| SurveyMath.distance(c, x) < MIN_GAP }
          cuts[i] << x unless corner
          stops << [t, corner || x]
        end
        stops.sort_by(&:first).map(&:last).each_cons(2) do |u, v|
          next if SurveyMath.distance(u, v) < 1e-9
          middle = [(u[0] + v[0]) / 2.0, (u[1] + v[1]) / 2.0]
          (Tin.inside?(middle, path) || on_path?(middle, path) ? inside : outside) << [u, v]
        end
      end
      [inside, outside.select { |u, v| u.size > 2 && v.size > 2 }, cuts]
    end

    def on_path?(p, path)
      path.each_with_index.any? { |c, i| to_segment(p[0], p[1], path[i - 1], c) < 0.002 }
    end

    # Where each side of a path needs points to follow the ground: at every edge of
    # a simple one, at regular steps on a detailed one. Not along sides that stay.
    def edges_across(data, path, ring, size)
      edges = data['triangles'].flat_map { |a, b, c| [[a, b], [b, c], [c, a]] }.map(&:sort).uniq
      step = Math.sqrt(SurveyMath.signed_area(path, [0.0] * path.size).abs / [size, 50].max)
      path.each_index.map do |i|
        a = path[i]
        b = path[(i + 1) % path.size]
        next [] if on_path?([(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0], ring)
        if edges.size < 400
          edges.map do |u, v|
            t = crossing(a, b, data['points'][u], data['points'][v])
            t && [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
          end.compact
        else
          n = [(SurveyMath.distance(a, b) / step).ceil, 1].max
          (1...n).map { |k| [a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n] }
        end
      end
    end

    # Finds the height at a place: on the ground itself, or outside it on what is
    # remembered of the ground around.
    def height_around(points, triangles, ring, around)
      wide = nil
      lambda do |p|
        near = around.empty? || Tin.inside?(p, ring)
        next Tin.elevation_at(p[0], p[1], points, triangles) if near
        wide ||= begin
          Tin.surface(points + around)
        rescue ArgumentError
          [points, triangles]
        end
        Tin.elevation_at(p[0], p[1], *wide)
      end
    end

    def check_outline(path)
      raise ArgumentError, 'The outline needs at least 3 corners' if path.size < 3
      raise ArgumentError, 'The outline crosses itself' if crossed?(path)
      raise ArgumentError, 'The outline is too small' if SurveyMath.signed_area(path, [0.0] * path.size).abs < 0.01
    end

    # A new flat ground, or one with a height for each place from the block.
    def flat(corners, bulges, length = nil)
      corners = floats(corners)
      path = SurveyMath.outline(corners, bulges, true, length)
      path = path.each_with_index.reject { |p, i| SurveyMath.distance(p, path[i - 1]) < 1e-4 }.map(&:first)
      check_outline(path)
      path = path.reverse if SurveyMath.signed_area(path, [0.0] * path.size) < 0
      rim = path.map { |x, y| [x, y, (yield x, y)] }
      made = rebuild({}, rim, [], [])
      { 'points' => made['points'], 'triangles' => made['triangles'], 'lines' => [],
        'sketch' => { 'points' => corners, 'bulges' => bulges, 'segment' => length } }
    end

    def to_segment(x, y, a, b)
      dx = b[0] - a[0]
      dy = b[1] - a[1]
      len2 = dx * dx + dy * dy
      t = len2 > 0 ? [[((x - a[0]) * dx + (y - a[1]) * dy) / len2, 0.0].max, 1.0].min : 0.0
      Math.hypot(x - a[0] - dx * t, y - a[1] - dy * t)
    end
  end
end
