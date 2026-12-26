# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Changes to the corners and sides of an outline. Pure geometry in metres; what is
  # given stays as it was. Side i runs from corner i to the next one.
  module Outline
    LEVEL = 0.17 # sine of the smallest angle at which a side slides along its neighbour

    module_function

    # Moves a side sideways, to its left. Its ends slide along the sides next to it, so
    # that those keep their bearings; next to a curve they go straight across.
    def slide(points, bulges, i, distance, closed = true)
      n = points.size
      j = (i + 1) % n
      a = points[i]
      b = points[j]
      way = unit(a, b)
      left = [-way[1], way[0]]
      before = closed || i > 0 ? (i - 1) % n : nil
      after = closed || j < n - 1 ? j : nil
      out = points.dup
      out[i] = slid(a, before && points[before], before && bulges[before], left, distance)
      out[j] = slid(b, after && points[(j + 1) % n], after && bulges[after], left, distance)
      raise ArgumentError, 'That is as far as this side goes' unless same_way?(a, b, out[i], out[j])
      out
    end

    def slid(corner, other, bulge, left, distance)
      if other && (bulge || 0.0).abs < 1e-9 && SurveyMath.distance(corner, other) > 1e-6
        w = unit(corner, other)
        rise = w[0] * left[0] + w[1] * left[1]
        if rise.abs > LEVEL
          run = distance / rise
          raise ArgumentError, 'That is as far as this side goes' if run > SurveyMath.distance(corner, other) - 0.01
          return [corner[0] + w[0] * run, corner[1] + w[1] * run]
        end
      end
      [corner[0] + left[0] * distance, corner[1] + left[1] * distance]
    end

    def same_way?(a, b, c, d)
      (b[0] - a[0]) * (d[0] - c[0]) + (b[1] - a[1]) * (d[1] - c[1]) > 0 && SurveyMath.distance(c, d) > 0.01
    end

    def unit(a, b)
      length = SurveyMath.distance(a, b)
      raise ArgumentError, 'That side is too short' if length < 1e-6
      [(b[0] - a[0]) / length, (b[1] - a[1]) / length]
    end

    # How far p is to the left of a side.
    def aside(points, i, p)
      a = points[i]
      way = unit(a, points[(i + 1) % points.size])
      way[0] * (p[1] - a[1]) - way[1] * (p[0] - a[0])
    end

    # Takes a corner away: the sides next to it become one straight side.
    def without_corner(points, bulges, i, closed = true)
      few?(points, closed)
      points = points.dup
      bulges = bulges.dup
      points.delete_at(i)
      bulges[i - 1] = 0.0 if closed || i > 0
      bulges.delete_at(i)
      [points, bulges]
    end

    # Takes a side away: the one before it runs on to its end. The first corner stays.
    def without_side(points, bulges, i, closed = true)
      few?(points, closed)
      points = points.dup
      bulges = bulges.dup
      points.delete_at(i.zero? ? 1 : i)
      bulges.delete_at(i)
      [points, bulges]
    end

    def few?(points, closed)
      raise ArgumentError, closed ? 'A lot needs at least 3 corners' : 'A line needs at least 2 corners' if points.size <= (closed ? 3 : 2)
    end

    def middle(points, bulges, i)
      line = SurveyMath.segment_points(points[i], points[(i + 1) % points.size], bulges[i])
      return line[line.size / 2] if line.size > 2
      [(line[0][0] + line[1][0]) / 2.0, (line[0][1] + line[1][1]) / 2.0]
    end

    # A new corner in the middle of a side; an arc becomes two arcs of the same circle.
    def with_middle(points, bulges, i)
      half = bulges[i].abs > 1e-9 ? Math.tan(Math.atan(bulges[i]) / 2.0) : 0.0
      [points.dup.insert(i + 1, middle(points, bulges, i)), bulges[0...i] + [half, half] + bulges[(i + 1)..-1]]
    end

    # What is under the mouse: [:corner, i], [:middle, i], [:side, i] or nil. at: gives
    # the place of a point on the screen.
    def under(points, bulges, sides, x, y, reach, &at)
      seen = points.map(&at)
      near = ->(s) { Math.hypot(s[0] - x, s[1] - y) }
      i = points.each_index.min_by { |k| near.call(seen[k]) }
      return [:corner, i] if near.call(seen[i]) < reach
      i = sides.min_by { |k| near.call(at.call(middle(points, bulges, k))) }
      return [:middle, i] if i && near.call(at.call(middle(points, bulges, i))) < reach * 0.7
      far, i = sides.map { |k| [gap(points, bulges, k, seen, x, y, &at), k] }.min_by(&:first)
      far && far < reach ? [:side, i] : nil
    end

    def gap(points, bulges, i, seen, x, y, &at)
      j = (i + 1) % points.size
      line = bulges[i].abs < 1e-9 ? [seen[i], seen[j]] : SurveyMath.segment_points(points[i], points[j], bulges[i]).map(&at)
      line.each_cons(2).map { |a, b| TopoEdit.to_segment(x, y, a, b) }.min
    end

    # --- sides that were typed

    # Places the corners so that every typed side gets its size, and the lot stays
    # closed: the sides next to it follow. ends: { side => its new end - its start }.
    # Corner 1 stays. nil when all sides are typed, as then none can follow.
    def fit(points, ends)
      n = points.size
      return nil if ends.size >= n
      out = points.map(&:dup)
      tail = n
      tail -= 1 while ends[tail - 1]
      (0...tail).each { |i| out[i + 1] = plus(out[i], ends[i], 1) if ends[i] }
      (n - 1).downto(tail) { |i| out[i] = plus(out[(i + 1) % n], ends[i], -1) }
      out
    end

    def plus(p, v, sign)
      [p[0] + v[0] * sign, p[1] + v[1] * sign]
    end
  end
end
