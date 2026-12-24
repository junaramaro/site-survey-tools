# encoding: UTF-8
# frozen_string_literal: true

# Splits a closed boundary into lots by area. Pure Ruby, metres.
#
# Internally a shape is a list of [point, tag] vertices, where tag describes the
# edge leaving that vertex: an index into the list of arcs, or nil for a straight
# edge. This lets curved sides come out of the split as true curves again.
module SiteSurveyTools
  module Subdivide
    ARC_ERROR = 0.001 # sq.m that breaking an arc into straight pieces may cost
    ARC_PIECES = 2000 # most pieces per arc

    module_function

    # points/bulges: the parcel. options:
    #   'method'    'parallel' or 'fan'
    #   'mode'      'equal' (count lots), 'area' (count lots of a given area) or
    #               'unequal' (each lot has its own size)
    #   'lots'      unequal: [{ 'name', 'size' }]
    #   'by'        unequal: what the sizes are: 'area' (sq.m), 'percent',
    #               'ratio' or 'frontage' (metres along the straight side 'side').
    #               Except with 'ratio', the last lot takes what is left.
    #   'count', 'area' (sq.m)
    #   'direction' parallel: a bearing, or "side 2" to run parallel to that side
    #   'corner'    fan: corner number the division lines start from
    #   'reverse'   start from the other end
    #   'areas'     exact areas of all lots but the last; overrides mode and count
    # Returns [{ 'points', 'bulges', 'area' }]. In 'area' mode the last one is
    # the remainder. All but the last also have 'cut', the two ends of the
    # division line to the next lot.
    def split(points, bulges, options)
      raise ArgumentError, 'The parcel needs at least 3 sides or a curve' if points.size < 2
      options = resolve(points, bulges, options)
      if options['method'] == 'fan'
        fan(points, bulges, options)
      else
        parallel(points, bulges, options)
      end
    end

    # Areas of all lots, in order.
    def areas(points, bulges, options)
      total = area(build_shape(points, bulges).first)
      list = targets(total, resolve(points, bulges, options))
      list + [total - list.inject(0.0, :+)]
    end

    # Turns the sizes of unequal lots into exact areas.
    def resolve(points, bulges, options)
      return options if options['areas'] || options['mode'] != 'unequal'
      rows = options['lots'] || []
      raise ArgumentError, 'Number of lots must be 2 to 200' unless rows.size.between?(2, 200)
      by = options['by']
      rows = rows[0...-1] unless by == 'ratio'
      sizes = rows.each_with_index.map do |row, i|
        size = SurveyMath.number(row['size'])
        next size if size && size > 0
        name = row['name'].to_s.strip.empty? ? "Lot #{i + 1}" : row['name']
        raise ArgumentError, "Enter a size for #{name}"
      end
      total = area(build_shape(points, bulges).first)
      sum = sizes.inject(0.0, :+)
      list = case by
             when 'percent' then sizes.map { |s| total * s / 100.0 }
             when 'ratio' then sizes[0...-1].map { |s| total * s / sum }
             when 'frontage' then frontage_areas(points, bulges, options, sizes)
             else sizes
             end
      left = total - list.inject(0.0, :+)
      if left < 0.01
        raise ArgumentError, format('Nothing is left for the last lot: the others are %.2f sq.m and the parcel is %.2f sq.m',
                                    total - left, total)
      end
      options.merge('areas' => list)
    end

    # Areas of lots with given widths along one straight side, starting at the
    # end where lot 1 is.
    def frontage_areas(points, bulges, options, widths)
      raise ArgumentError, 'Lots by frontage need parallel division lines' if options['method'] == 'fan'
      a, b, length = frontage_side(points, bulges, options)
      sum = widths.inject(0.0, :+)
      if sum > length - 0.01
        raise ArgumentError, format('The widths add up to %.2f m, but the road side is %.2f m long', sum, length)
      end
      shape, _, height = parallel_frame(points, bulges, options)
      low, high = [height.call(a), height.call(b)].minmax
      raise ArgumentError, 'The division lines run along the road. Choose another direction.' if high - low < length * 0.01
      along = 0.0
      before = 0.0
      widths.map do |width|
        along += width
        cut = low + (high - low) * along / length
        raise ArgumentError, 'A division line would break a lot into separate pieces' if crossings(shape, height, cut) > 2
        reached = area(clip(shape, height, cut, 1))
        lot = reached - before
        before = reached
        lot
      end
    end

    def frontage_side(points, bulges, options)
      i = options['side'].to_i - 1
      raise ArgumentError, 'Pick the road side first' unless i >= 0 && i < points.size
      raise ArgumentError, 'The road side must be straight, not a curve' if (bulges[i] || 0.0).abs > 1e-9
      a = points[i]
      b = points[(i + 1) % points.size]
      [a, b, SurveyMath.distance(a, b)]
    end

    # The division line that passes through a point (such as the mouse):
    # { 'cut' => its two ends, 'area' => total area of the lots before it },
    # or nil where no single line can go.
    def line_at(points, bulges, options, point)
      if options['method'] == 'fan'
        fan_line_at(points, bulges, options, point)
      else
        shape, _, height = parallel_frame(points, bulges, options)
        cut = height.call(point)
        ends = cut_points(shape, height, cut)
        ends.size == 2 ? { 'cut' => ends, 'area' => area(clip(shape, height, cut, 1)) } : nil
      end
    end

    # --- shapes ----------------------------------------------------------------

    # Returns [shape, arcs, corner_indices]. The shape is counter-clockwise.
    def build_shape(points, bulges)
      shape = []
      arcs = []
      corners = []
      points.each_with_index do |a, i|
        b = points[(i + 1) % points.size]
        bulge = bulges[i] || 0.0
        corners << shape.size
        if bulge.abs < 1e-9
          shape << [a, nil]
        else
          seg = SurveyMath.segment_points(a, b, bulge, arc_step(a, b, bulge))
          arcs << { center: center_of(a, b, bulge), sign: bulge > 0 ? 1 : -1 }
          seg[0...-1].each { |p| shape << [p, arcs.size - 1] }
        end
      end

      if area(shape) < 0
        n = shape.size
        # Reversed order: each edge keeps its tag but starts at its other end.
        shape = (0...n).map { |i| [shape[(n - i) % n][0], shape[(n - i - 1) % n][1]] }
        arcs = arcs.map { |arc| { center: arc[:center], sign: -arc[:sign] } }
        corners = corners.map { |c| (n - c) % n }
      end
      [shape, arcs, corners]
    end

    # Angle step in degrees. n pieces lose length^3 / (12 r n^2) of area.
    def arc_step(a, b, bulge)
      length = SurveyMath.segment_length(a, b, bulge)
      n = Math.sqrt(length**3 / (12.0 * SurveyMath.arc_radius(a, b, bulge) * ARC_ERROR))
      n = [[n.ceil, 8].max, ARC_PIECES].min
      SurveyMath.sweep(bulge).abs * 180.0 / Math::PI / n
    end

    def center_of(a, b, bulge)
      delta = SurveyMath.sweep(bulge)
      chord = SurveyMath.distance(a, b)
      h = (chord / 2.0) / Math.tan(delta / 2.0)
      [(a[0] + b[0]) / 2.0 - (b[1] - a[1]) / chord * h,
       (a[1] + b[1]) / 2.0 + (b[0] - a[0]) / chord * h]
    end

    def area(shape)
      return 0.0 if shape.size < 3
      o = shape.first[0]
      sum = 0.0
      shape.each_with_index do |(a, _), i|
        b = shape[(i + 1) % shape.size][0]
        sum += (a[0] - o[0]) * (b[1] - o[1]) - (b[0] - o[0]) * (a[1] - o[1])
      end
      sum / 2.0
    end

    # Drops zero-length edges.
    def clean(shape)
      shape.each_with_index.reject do |(p, _), i|
        SurveyMath.distance(p, shape[(i + 1) % shape.size][0]) < 1e-6
      end.map(&:first)
    end

    # Turns a shape back into corners and bulges, rejoining arc pieces.
    def to_boundary(shape, arcs)
      shape = clean(shape)
      n = shape.size
      start = (0...n).find { |i| shape[i][1].nil? || shape[i - 1][1] != shape[i][1] } || 0
      ring = shape.rotate(start)
      points = []
      bulges = []
      i = 0
      while i < n
        point, tag = ring[i]
        j = i + 1
        j += 1 while tag && j < n && ring[j][1] == tag
        points << point
        if tag
          arc = arcs[tag]
          finish = ring[j % n][0]
          c = arc[:center]
          turn = Math.atan2(finish[1] - c[1], finish[0] - c[0]) - Math.atan2(point[1] - c[1], point[0] - c[0])
          turn = arc[:sign] > 0 ? turn % (2 * Math::PI) : -(-turn % (2 * Math::PI))
          bulges << Math.tan(turn / 4.0)
        else
          bulges << 0.0
        end
        i = j
      end
      { 'points' => points, 'bulges' => bulges,
        'area' => SurveyMath.signed_area(points, bulges).abs }
    end

    # Areas of the lots to cut off, in order.
    def targets(total, options)
      if options['areas']
        list = options['areas'].map(&:to_f)
        if list.any? { |a| a <= 0 } || list.inject(0.0, :+) >= total
          raise ArgumentError, 'The lot areas do not fit in the parcel'
        end
        return list
      end
      count = options['count'].to_i
      if options['mode'] == 'area'
        each = SurveyMath.number(options['area'])
        raise ArgumentError, 'Enter the lot area in sq.m' unless each && each > 0
        count = [((total - 0.01) / each).floor, 1].max if count < 1 # as many as fit
        raise ArgumentError, 'Too many lots (limit 200)' if count > 200
        if each * count >= total - 0.001
          raise ArgumentError, format('%d lot(s) of %.2f sq.m do not fit in %.2f sq.m', count, each, total)
        end
        Array.new(count, each)
      else
        raise ArgumentError, 'Number of lots must be 2 to 200' unless count >= 2 && count <= 200
        Array.new(count - 1, total / count)
      end
    end

    # --- parallel division lines ----------------------------------------------

    # Returns [shape, arcs, height], where height measures how far a point is
    # across the division lines.
    def parallel_frame(points, bulges, options)
      az = line_direction(points, options['direction'], options) * Math::PI / 180.0
      # Unit normal to the division lines, pointing east (or north), so that
      # lot 1 is the westmost (or southmost).
      normal = [Math.cos(az), -Math.sin(az)]
      flip = normal[0] < -1e-9 || (normal[0].abs <= 1e-9 && normal[1] < 0)
      flip = !flip if options['reverse']
      normal = normal.map { |v| -v } if flip

      shape, arcs, = build_shape(points, bulges)
      origin = shape.first[0]
      [shape, arcs, ->(p) { (p[0] - origin[0]) * normal[0] + (p[1] - origin[1]) * normal[1] }]
    end

    def parallel(points, bulges, options)
      shape, arcs, height = parallel_frame(points, bulges, options)
      cuts = []
      lots = []
      rest = shape
      targets(area(shape), options).each do |target|
        low, high = rest.map { |p, _| height.call(p) }.minmax
        60.times do
          mid = (low + high) / 2.0
          area(clip(rest, height, mid, 1)) < target ? low = mid : high = mid
        end
        cut = (low + high) / 2.0
        if crossings(rest, height, cut) > 2
          raise ArgumentError, 'A division line would break a lot into separate pieces. ' \
                               'Try another direction or the fan method.'
        end
        cuts << cut_points(rest, height, cut)
        lots << clean(clip(rest, height, cut, 1))
        rest = clean(clip(rest, height, cut, -1))
      end
      lots << rest
      lots.each_with_index.map { |s, i| to_boundary(s, arcs).merge('cut' => cuts[i]) }
    end

    # Where the outline crosses the cut.
    def cut_points(shape, height, cut)
      (0...shape.size).map do |i|
        a = shape[i - 1][0]
        b = shape[i][0]
        fa = height.call(a) - cut
        fb = height.call(b) - cut
        next if (fa <= 0) == (fb <= 0)
        t = fa / (fa - fb)
        [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
      end.compact
    end

    def line_direction(points, text, options = {})
      s = text.to_s.strip
      if s.empty? && options['mode'] == 'unequal' && options['by'] == 'frontage' # square to the road
        i = options['side'].to_i - 1
        raise ArgumentError, 'Pick the road side first' unless i >= 0 && i < points.size
        return SurveyMath.azimuth(points[i], points[(i + 1) % points.size]) + 90.0
      end
      if (m = s.match(/\Aside\s*#?\s*(\d+)\z/i))
        i = m[1].to_i - 1
        raise ArgumentError, "There is no side #{m[1]}" unless i >= 0 && i < points.size
        return SurveyMath.azimuth(points[i], points[(i + 1) % points.size])
      end
      raise ArgumentError, 'Enter the direction of the division lines (a bearing, or "side 2")' if s.empty?
      SurveyMath.parse_bearing(s)
    end

    # Part of the shape below the cut (side = 1) or above it (side = -1).
    def clip(shape, height, cut, side)
      out = []
      shape.each_with_index do |(a, tag), i|
        b = shape[(i + 1) % shape.size][0]
        fa = (height.call(a) - cut) * side
        fb = (height.call(b) - cut) * side
        out << [a, tag] if fa <= 0
        next if (fa <= 0) == (fb <= 0)
        t = fa / (fa - fb)
        x = [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
        # Leaving the kept side, the next edge runs along the cut line.
        out << [x, fa <= 0 ? nil : tag]
      end
      out
    end

    def crossings(shape, height, cut)
      (0...shape.size).count do |i|
        (height.call(shape[i - 1][0]) <= cut) != (height.call(shape[i][0]) <= cut)
      end
    end

    # --- fan: division lines from one corner -----------------------------------

    # Returns [mirror, shape, arcs, ring], where ring starts at the pivot.
    def fan_frame(points, bulges, options)
      corner = options['corner'].to_i
      unless corner >= 1 && corner <= points.size
        raise ArgumentError, "Pivot corner must be 1 to #{points.size}"
      end
      # Going the other way round is the same as splitting the mirror image.
      mirror = options['reverse'] ? -1.0 : 1.0
      flipped = points.map { |p| [p[0] * mirror, p[1]] }
      shape, arcs, corners = build_shape(flipped, bulges.map { |b| b * mirror })

      [mirror, shape, arcs, shape.rotate(corners[corner - 1])]
    end

    def fan_line_at(points, bulges, options, point)
      mirror, shape, _, ring = fan_frame(points, bulges, options)
      pivot = ring.first[0]
      dx = point[0] * mirror - pivot[0]
      dy = point[1] - pivot[1]
      swept = 0.0
      best = nil
      ring.drop(1).map(&:first).each_cons(2) do |a, b|
        ax = a[0] - pivot[0]
        ay = a[1] - pivot[1]
        bx = b[0] - pivot[0]
        by = b[1] - pivot[1]
        ca = dx * ay - dy * ax
        cb = dx * by - dy * bx
        if ca <= 0 && cb > 0 # the line leaves the parcel through this side
          t = ca / (ca - cb)
          qx = ax + (bx - ax) * t
          qy = ay + (by - ay) * t
          far = Math.hypot(qx, qy)
          if qx * dx + qy * dy > 0 && (best.nil? || far < best[0])
            best = [far, [pivot[0] + qx, pivot[1] + qy], swept + (ax * qy - qx * ay) / 2.0]
          end
        end
        swept += (ax * by - bx * ay) / 2.0
      end
      return nil unless best && sees?(shape, pivot, best[1])
      { 'cut' => [pivot, best[1]].map { |x, y| [x * mirror, y] }, 'area' => best[2] }
    end

    def fan(points, bulges, options)
      mirror, shape, arcs, ring = fan_frame(points, bulges, options)
      cuts = []
      pivot = ring.first[0]
      n = ring.size
      triangle = lambda do |a, b|
        ((a[0] - pivot[0]) * (b[1] - pivot[1]) - (b[0] - pivot[0]) * (a[1] - pivot[1])) / 2.0
      end

      lots = []
      previous = [ring[1]] # first vertex of the current lot, after the pivot
      index = 1            # edge being swept: ring[index] to ring[index + 1]
      start = ring[1][0]
      swept = 0.0          # area between the pivot and the start of that piece
      goal = 0.0
      first_tag = ring[0][1]
      targets(area(shape), options).each do |target|
        goal += target
        # Area already lying on the first side counts as zero: it starts at the pivot.
        while index < n - 1 && swept + triangle.call(start, ring[index + 1][0]) < goal - 1e-9
          swept += triangle.call(start, ring[index + 1][0])
          index += 1
          start = ring[index][0]
          previous << ring[index]
        end
        finish = ring[(index + 1) % n][0]
        step = triangle.call(start, finish)
        raise ArgumentError, 'Cannot divide from this corner. Choose another one.' if step.abs < 1e-12
        f = [[(goal - swept) / step, 0.0].max, 1.0].min
        q = [start[0] + (finish[0] - start[0]) * f, start[1] + (finish[1] - start[1]) * f]
        unless sees?(shape, pivot, q)
          raise ArgumentError, 'A division line would leave the parcel. Choose another corner.'
        end
        cuts << [pivot, q].map { |x, y| [x * mirror, y] }
        lots << [[pivot, first_tag]] + previous + [[q, nil]]
        # The next lot starts with the cut line from the pivot to q.
        first_tag = nil
        previous = [[q, ring[index][1]]]
        start = q
        swept = goal
      end
      lots << [[pivot, nil]] + previous + ring[(index + 1)..-1]

      lots.each_with_index.map do |lot, i|
        b = to_boundary(lot, arcs).merge('cut' => cuts[i])
        next b if mirror > 0
        b.merge('points' => b['points'].map { |p| [-p[0], p[1]] }, 'bulges' => b['bulges'].map { |v| -v })
      end
    end

    # True when the straight line from a to b stays inside the shape.
    def sees?(shape, a, b)
      # Which side of line pq the point r is on; 0 within a micrometre of it,
      # so that an end lying on an edge does not count as crossing it.
      side = lambda do |p, q, r|
        cross = (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0])
        cross.abs <= 1e-6 * SurveyMath.distance(p, q) ? 0 : (cross <=> 0)
      end
      crosses = (0...shape.size).any? do |i|
        c = shape[i - 1][0]
        d = shape[i][0]
        side.call(a, b, c) * side.call(a, b, d) < 0 && side.call(c, d, a) * side.call(c, d, b) < 0
      end
      !crosses && Tin.inside?([(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0], shape.map(&:first))
    end
  end
end
