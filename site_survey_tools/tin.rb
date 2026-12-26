# encoding: UTF-8
# frozen_string_literal: true

# Triangulated irregular network: Delaunay, boundary clipping, contours. Pure Ruby.
module SiteSurveyTools
  module Tin
    module_function

    # Removes points that share the same plan position (within tol).
    def dedupe(points, tol = 0.002)
      seen = {}
      points.each do |p|
        key = [(p[0] / tol).round, (p[1] / tol).round]
        seen[key] ||= p
      end
      seen.values
    end

    # Bowyer-Watson with an x-sweep. Returns counter-clockwise index triples.
    # required: pairs of point indices that must be joined by a triangle edge.
    def triangulate(points, required = [])
      n = points.size
      return [] if n < 3
      xs = points.map { |p| p[0] }
      ys = points.map { |p| p[1] }
      cx = (xs.min + xs.max) / 2.0
      cy = (ys.min + ys.max) / 2.0
      span = [xs.max - xs.min, ys.max - ys.min].max / 2.0
      return [] if span <= 0

      # Normalise, with a tiny repeatable jitter to break grid and collinear ties.
      rng = Random.new(12_345)
      px = xs.map { |x| (x - cx) / span + (rng.rand - 0.5) * 2e-7 }
      py = ys.map { |y| (y - cy) / span + (rng.rand - 0.5) * 2e-7 }
      big = 1.0e4
      px.push(-big, big, 0.0)
      py.push(-big, -big, big)

      circle = lambda do |a, b, c|
        bx = px[b] - px[a]
        by = py[b] - py[a]
        qx = px[c] - px[a]
        qy = py[c] - py[a]
        d = 2.0 * (bx * qy - by * qx)
        return [a, b, c, 0.0, 0.0, Float::INFINITY, 0.0] if d.abs < 1e-30
        b2 = bx * bx + by * by
        c2 = qx * qx + qy * qy
        ux = (qy * b2 - by * c2) / d
        uy = (bx * c2 - qx * b2) / d
        r2 = ux * ux + uy * uy
        # Last: how far rounding may put a point on the wrong side of the circle.
        # It is large for the thin triangles along a straight boundary.
        [a, b, c, px[a] + ux, py[a] + uy, r2, r2 * (8e-15 * (b2 + c2) / d.abs + 1e-14)]
      end

      open = [circle.call(n, n + 1, n + 2)]
      done = []
      (0...n).sort_by { |i| px[i] }.each do |i|
        x = px[i]
        y = py[i]
        edges = {}
        keep = []
        open.each do |t|
          dx = x - t[3]
          dy = y - t[4]
          outside = dx * dx + dy * dy - t[5]
          if outside.abs <= t[6] # too close to call: use the exact form
            det = circle_det(px, py, t[0], t[1], t[2], i)
            outside = cross2(px, py, t[0], t[1], t[2]) > 0 ? -det : det
          end
          if dx > 0 && dx * dx > t[5] + t[6]
            done << t
          elsif outside <= 0
            [[t[0], t[1]], [t[1], t[2]], [t[2], t[0]]].each do |a, b|
              key = a < b ? [a, b] : [b, a]
              edges.key?(key) ? edges[key] = nil : edges[key] = [a, b]
            end
          else
            keep << t
          end
        end
        edges.each_value { |e| keep << circle.call(e[0], e[1], i) if e }
        open = keep
      end

      result = []
      flat = [] # positions in result of triangles with almost no area
      all = require_edges(done + open, required, px, py)
      all.each do |t|
        a, b, c = t[0], t[1], t[2]
        next if a >= n || b >= n || c >= n
        cross = (px[b] - px[a]) * (py[c] - py[a]) - (py[b] - py[a]) * (px[c] - px[a])
        longest = [(px[b] - px[a])**2 + (py[b] - py[a])**2,
                   (px[c] - px[b])**2 + (py[c] - py[b])**2,
                   (px[a] - px[c])**2 + (py[a] - py[c])**2].max
        flat << result.size if cross.abs <= longest * 2e-5
        result << (cross > 0 ? [a, b, c] : [a, c, b])
      end
      flat.empty? ? result : remove_flat(result, flat, px, py)
    end

    # Constrained Delaunay: flips edges until each required one is in the mesh.
    # eps: triangles thinner than this are not made.
    def require_edges(tris, required, px, py, eps = 0.0)
      return tris if required.empty?
      apex = {} # directed edge a, b => third corner of the triangle on its left
      near = {} # corner => any corner it is joined to
      put = lambda do |a, b, c|
        [[a, b, c], [b, c, a], [c, a, b]].each do |p, q, r|
          apex[[p, q]] = r
          near[p] = q
        end
      end
      tris.each { |a, b, c,| cross2(px, py, a, b, c) > 0 ? put.call(a, b, c) : put.call(a, c, b) }
      missing = required.reject { |a, b| apex.key?([a, b]) || apex.key?([b, a]) }
      return tris if missing.empty?

      missing.each do |a, b|
        crossing = crossed_edges(apex, near, px, py, a, b)
        made = []
        budget = crossing.size**2 * 4 + 100
        until crossing.empty? || (budget -= 1) < 0
          u, v = crossing.shift
          pq = flip(apex, put, px, py, u, v, eps)
          if pq.nil?
            crossing << [u, v] # not possible yet; try again after its neighbours
          elsif (pq & [a, b]).empty? &&
                (cross2(px, py, a, b, pq[0]) > 0) != (cross2(px, py, a, b, pq[1]) > 0)
            crossing << pq
          else
            made << pq
          end
        end
        restore_delaunay(apex, put, px, py, made.reject { |e| (e - [a, b]).empty? }, eps)
      end
      apex.each_with_object([]) { |((a, b), c), out| out << [a, b, c] if a < b && a < c }
    end

    # Edges cut by the line from corner a to corner b, in order.
    def crossed_edges(apex, near, px, py, a, b)
      x = first = near[a]
      return [] unless x
      # On the rim of the mesh, begin at the clockwise end.
      while (w = apex[[x, a]]) && w != first
        x = w
      end
      start = x
      loop do
        y = apex[[a, x]]
        return [] if y.nil?
        break if cross2(px, py, a, b, x) <= 0 && cross2(px, py, a, b, y) > 0
        x = y
        return [] if x == start
      end
      u = x
      v = apex[[a, x]]
      out = [[u, v]]
      loop do
        z = apex[[v, u]]
        return [] if z.nil?
        return out if z == b
        cross2(px, py, a, b, z) > 0 ? v = z : u = z
        out << [u, v]
      end
    end

    # Swaps the diagonal u-v for the other one. Returns the new edge, or nil if
    # the two triangles do not form a convex shape.
    def flip(apex, put, px, py, u, v, eps = 0.0)
      p = apex[[u, v]]
      q = apex[[v, u]]
      return nil unless p && q && cross2(px, py, u, q, p) > eps && cross2(px, py, q, v, p) > eps
      apex.delete([u, v])
      apex.delete([v, u])
      put.call(u, q, p)
      put.call(q, v, p)
      [p, q]
    end

    # Improves the triangles along a forced edge.
    def restore_delaunay(apex, put, px, py, edges, eps = 0.0)
      5.times do
        changed = false
        edges = edges.map do |u, v|
          p = apex[[u, v]]
          q = apex[[v, u]]
          next [u, v] unless p && q && in_circle?(px, py, u, v, p, q)
          swapped = flip(apex, put, px, py, u, v, eps)
          changed = true if swapped
          swapped || [u, v]
        end
        break unless changed
      end
    end

    def in_circle?(px, py, a, b, c, d)
      circle_det(px, py, a, b, c, d) > 1e-14
    end

    # Positive if d is inside the circle through the counter-clockwise a, b, c.
    def circle_det(px, py, a, b, c, d)
      r = [a, b, c].map do |i|
        x = px[i] - px[d]
        y = py[i] - py[d]
        [x, y, x * x + y * y]
      end
      r[0][0] * (r[1][1] * r[2][2] - r[1][2] * r[2][1]) -
        r[0][1] * (r[1][0] * r[2][2] - r[1][2] * r[2][0]) +
        r[0][2] * (r[1][0] * r[2][1] - r[1][1] * r[2][0])
    end

    # Removes flat triangles without losing points or leaving holes. A point
    # lying on the opposite side (a, c) is joined into the triangle behind that
    # side; a flat triangle on the outside is dropped; others are kept.
    def remove_flat(tris, flat, px, py)
      owner = {} # directed edge => triangle position
      sides = ->(t) { [[t[0], t[1]], [t[1], t[2]], [t[2], t[0]]] }
      tris.each_with_index { |t, i| sides.call(t).each { |e| owner[e] = i } }
      len2 = ->((a, b)) { (px[b] - px[a])**2 + (py[b] - py[a])**2 }
      budget = flat.size * 20 + 100
      until flat.empty? || (budget -= 1) < 0
        i = flat.shift
        t = tris[i]
        next unless t
        c, a = sides.call(t).max_by(&len2) # directed: this triangle is on its left
        mid = (t - [c, a]).first
        long = len2.call([c, a])
        next if cross2(px, py, *t).abs > long * 2e-5
        j = owner[[a, c]]
        if j.nil?
          sides.call(t).each { |e| owner.delete(e) }
          tris[i] = nil
          next
        end
        next if [len2.call([a, mid]), len2.call([mid, c])].min < long * 1e-6 # needle, harmless
        far = (tris[j] - [a, c]).first
        [t, tris[j]].each { |old| sides.call(old).each { |e| owner.delete(e) } }
        tris[i] = [a, mid, far]
        tris[j] = [mid, c, far]
        [i, j].each do |k|
          sides.call(tris[k]).each { |e| owner[e] = k }
          flat << k
        end
      end
      tris.compact
    end

    def cross2(px, py, a, b, c)
      (px[b] - px[a]) * (py[c] - py[a]) - (py[b] - py[a]) * (px[c] - px[a])
    end

    def inside?(pt, polygon)
      x = pt[0]
      y = pt[1]
      inside = false
      j = polygon.size - 1
      polygon.each_with_index do |p, i|
        q = polygon[j]
        if (p[1] > y) != (q[1] > y) &&
           x < (q[0] - p[0]) * (y - p[1]) / (q[1] - p[1]) + p[0]
          inside = !inside
        end
        j = i
      end
      inside
    end

    # Elevation on the surface at (x, y); outside it, a distance-weighted
    # average of the nearest points.
    def elevation_at(x, y, points, triangles)
      triangles.each do |t|
        a = points[t[0]]
        b = points[t[1]]
        c = points[t[2]]
        det = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        next if det.abs < 1e-12
        u = ((b[1] - c[1]) * (x - c[0]) + (c[0] - b[0]) * (y - c[1])) / det
        v = ((c[1] - a[1]) * (x - c[0]) + (a[0] - c[0]) * (y - c[1])) / det
        w = 1.0 - u - v
        return u * a[2] + v * b[2] + w * c[2] if u >= -1e-9 && v >= -1e-9 && w >= -1e-9
      end
      near = points.map { |p| [(p[0] - x)**2 + (p[1] - y)**2, p[2]] }.min_by(4, &:first)
      return near.first[1] if near.first[0] < 1e-10
      weights = near.map { |d2, _| 1.0 / d2 }
      near.each_with_index.inject(0.0) { |s, ((_, z), i)| s + z * weights[i] } /
        weights.inject(0.0, :+)
    end

    # Builds the surface. boundary is an optional polygon of [x, y].
    # Returns [points, triangles].
    def surface(points, boundary = nil)
      points = dedupe(points)
      raise ArgumentError, 'Need at least 3 different topo points' if points.size < 3
      base = triangulate(points)
      raise ArgumentError, 'The points are all in one straight line' if base.empty?
      return [points, base] unless boundary

      xs = boundary.map { |p| p[0] }
      ys = boundary.map { |p| p[1] }
      inner = points.select { |p| inside?(p, boundary) }
      area = (xs.max - xs.min) * (ys.max - ys.min)
      spacing = Math.sqrt(area / [inner.size, 50].max)

      loop_xy = []
      boundary.each_with_index do |a, i|
        b = boundary[(i + 1) % boundary.size]
        len = Math.hypot(b[0] - a[0], b[1] - a[1])
        next if len < 0.005
        n = [(len / spacing).ceil, 1].max
        n.times { |k| loop_xy << [a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n] }
      end
      rim = loop_xy.map { |x, y| [x, y, elevation_at(x, y, points, base)] }
      # Points almost on the boundary would make needle triangles.
      limit = spacing * 0.15
      inner = inner.reject { |p| rim.any? { |r| (r[0] - p[0]).abs < limit && (r[1] - p[1]).abs < limit } }

      all, kept = conform(rim, inner, boundary)
      raise ArgumentError, 'No surface inside the boundary. Do the points and boundary overlap?' if kept.empty?
      [all, kept]
    end

    # Triangulates inside a closed rim (points in order), with every rim side
    # as a triangle edge, and also the lines: pairs of positions in rim + inner.
    # Returns [points, triangles].
    def conform(rim, inner, polygon = nil, lines = [])
      polygon ||= rim.map { |p| [p[0], p[1]] }
      all = rim + inner
      tris = triangulate(all, (0...rim.size).map { |i| [i, (i + 1) % rim.size] } + lines)
      kept = tris.select do |a, b, c|
        mid = [(all[a][0] + all[b][0] + all[c][0]) / 3.0, (all[a][1] + all[b][1] + all[c][1]) / 3.0]
        inside?(mid, polygon)
      end
      [all, kept]
    end

    # Drops points that no triangle uses and renumbers the triangles.
    def compact(points, triangles)
      used = triangles.flatten.uniq.sort
      number = {}
      used.each_with_index { |old, i| number[old] = i }
      [used.map { |i| points[i] }, triangles.map { |t| t.map { |i| number[i] } }]
    end

    # Directed edges used by only one triangle (interior on the left).
    def rim_edges(triangles)
      directed = {}
      triangles.each do |a, b, c|
        [[a, b], [b, c], [c, a]].each { |e| directed[e] = true }
      end
      directed.keys.reject { |a, b| directed[[b, a]] }
    end

    # How much a triangle rises to x and to y.
    def slope_of(a, b, c)
      ux, uy, uz = [0, 1, 2].map { |i| b[i] - a[i] }
      vx, vy, vz = [0, 1, 2].map { |i| c[i] - a[i] }
      det = ux * vy - uy * vx
      return [0.0, 0.0] if det.abs < 1e-12
      [(uz * vy - vz * uy) / det, (ux * vz - vx * uz) / det]
    end

    # Returns { level => [[p1, p2], ...] } with points as [x, y, z, rise to x, rise to y].
    def contours(points, triangles, interval)
      result = {}
      return result unless interval && interval > 0
      zs = points.map { |p| p[2] }
      if (zs.max - zs.min) / interval > 2000
        raise ArgumentError, format('A contour interval of %g m is too small: the heights run from %.2f to %.2f m. ' \
                                    'If that range looks wrong, check the units and the points.', interval, zs.min, zs.max)
      end
      triangles.each do |t|
        tri = t.map { |i| points[i] }
        lo, hi = tri.map { |p| p[2] }.minmax
        slope = nil
        ((lo / interval).ceil..(hi / interval).floor).each do |k|
          level = k * interval
          cut = level + 1e-7 # avoids passing exactly through a vertex
          hits = []
          3.times do |i|
            a = tri[i]
            b = tri[(i + 1) % 3]
            next if (a[2] < cut) == (b[2] < cut)
            f = (cut - a[2]) / (b[2] - a[2])
            slope ||= slope_of(*tri)
            hits << [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, level, *slope]
          end
          (result[k] ||= []) << hits if hits.size == 2
        end
      end
      result.keys.sort.each_with_object({}) { |k, h| h[k * interval] = result[k] }
    end

    # Joins loose segments into long lines, which SketchUp draws much faster.
    def chains(segments)
      key = ->(p) { [(p[0] * 1e5).round, (p[1] * 1e5).round] }
      ends = Hash.new { |h, k| h[k] = [] }
      kept = segments.reject { |a, b| key.call(a) == key.call(b) }
      kept.each_with_index { |s, i| s.each { |p| ends[key.call(p)] << i } }
      used = {}
      go_on = lambda do |chain|
        loop do
          at = key.call(chain.last)
          i = ends[at].find { |k| !used[k] }
          break unless i && ends[at].size == 2
          used[i] = true
          a, b = kept[i]
          chain << (key.call(a) == at ? b : a)
        end
        chain
      end
      kept.each_with_index.map do |s, i|
        next if used[i]
        used[i] = true
        go_on.call(go_on.call(s.dup).reverse)
      end.compact
    end
  end
end
