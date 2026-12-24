# encoding: UTF-8
# frozen_string_literal: true

# Earthwork volumes. Pure Ruby; metres and cubic metres.
# Volumes are integrated exactly over the triangles, so they do not depend on
# SketchUp being able to build a solid.
module SiteSurveyTools
  module Earth
    # Finds triangles by their position in plan.
    class Grid
      def initialize(points, triangles)
        @points = points
        @triangles = triangles
        xs = points.map { |p| p[0] }
        ys = points.map { |p| p[1] }
        @x0 = xs.min || 0.0
        @y0 = ys.min || 0.0
        area = [(xs.max || 0) - @x0, 1e-3].max * [(ys.max || 0) - @y0, 1e-3].max
        @size = Math.sqrt(area / [triangles.size, 1].max) * 2.0
        @cells = {}
        @large = [] # triangles over so many cells that listing them is a waste
        triangles.each_with_index do |t, i|
          range = cells_of(*Earth.box(t.map { |v| points[v] }))
          if range[0].size * range[1].size > 400
            @large << i
          else
            range[0].each { |cx| range[1].each { |cy| (@cells[[cx, cy]] ||= []) << i } }
          end
        end
      end

      # Positions of the triangles whose plan box meets the box.
      def near(box)
        xr, yr = cells_of(*box)
        found = @large.dup
        if xr.size * yr.size > @cells.size
          @cells.each { |(cx, cy), list| found.concat(list) if xr.cover?(cx) && yr.cover?(cy) }
        else
          xr.each { |cx| yr.each { |cy| (list = @cells[[cx, cy]]) && found.concat(list) } }
        end
        found.uniq.select do |i|
          b = Earth.box(@triangles[i].map { |v| @points[v] })
          b[0] <= box[2] && b[2] >= box[0] && b[1] <= box[3] && b[3] >= box[1]
        end
      end

      private

      def cells_of(x0, y0, x1, y1)
        [((x0 - @x0) / @size).floor..((x1 - @x0) / @size).floor,
         ((y0 - @y0) / @size).floor..((y1 - @y0) / @size).floor]
      end
    end

    module_function

    # [min x, min y, max x, max y]
    def box(pts)
      xs = pts.map { |p| p[0] }
      ys = pts.map { |p| p[1] }
      [xs.min, ys.min, xs.max, ys.max]
    end

    def plan_area(a, b, c)
      ((b[0] - a[0]) * (c[1] - a[1]) - (c[0] - a[0]) * (b[1] - a[1])) / 2.0
    end

    # Height over plan as z = f[0] + f[1] * (x - f[3]) + f[2] * (y - f[4]).
    def plane(a, b, c)
      d = 2.0 * plan_area(a, b, c)
      u = b[2] - a[2]
      v = c[2] - a[2]
      [a[2], (u * (c[1] - a[1]) - v * (b[1] - a[1])) / d, (v * (b[0] - a[0]) - u * (c[0] - a[0])) / d, a[0], a[1]]
    end

    def height(f, p)
      f[0] + f[1] * (p[0] - f[3]) + f[2] * (p[1] - f[4])
    end

    # The part of polygon where the block is >= 0 (the block must be linear).
    def keep(polygon)
      values = polygon.map { |p| yield p }
      return polygon if values.all? { |v| v >= 0 }
      out = []
      polygon.each_index do |i|
        j = (i + 1) % polygon.size
        a = values[i]
        b = values[j]
        out << polygon[i] if a >= 0
        next if (a >= 0) == (b >= 0)
        t = a / (a - b)
        p = polygon[i]
        q = polygon[j]
        out << [p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t]
      end
      out
    end

    # Plan overlap of two counter-clockwise triangles.
    def overlap(one, two)
      polygon = one.map { |p| [p[0], p[1]] }
      3.times do |i|
        a = two[i]
        b = two[(i + 1) % 3]
        polygon = keep(polygon) { |p| (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]) }
        return [] if polygon.size < 3
      end
      polygon
    end

    # Integral of a linear function over a polygon.
    def integrate(polygon)
      sum = 0.0
      a = polygon[0]
      va = yield a
      (1...polygon.size - 1).each do |i|
        b = polygon[i]
        c = polygon[i + 1]
        sum += plan_area(a, b, c) * (va + (yield b) + (yield c)) / 3.0
      end
      sum
    end

    def positive_part(polygon, &block)
      part = keep(polygon, &block)
      part.size < 3 ? 0.0 : integrate(part, &block)
    end

    # Volume of a closed mesh (triangles facing outward).
    def mesh_volume(points, triangles)
      o = points[triangles[0][0]]
      triangles.inject(0.0) do |sum, (i, j, k)|
        a, b, c = [points[i], points[j], points[k]].map { |p| [p[0] - o[0], p[1] - o[1], p[2] - o[2]] }
        sum + (a[0] * (b[1] * c[2] - b[2] * c[1]) + a[1] * (b[2] * c[0] - b[0] * c[2]) + a[2] * (b[0] * c[1] - b[1] * c[0])) / 6.0
      end
    end

    # Volume of a closed mesh that lies in the ground: below the surface and
    # above the flat base.
    def buried_volume(points, triangles, ground, ground_triangles, base, grid = nil)
      grid ||= Grid.new(ground, ground_triangles)
      total = 0.0
      triangles.each do |t|
        face = t.map { |i| points[i] }
        area = plan_area(*face)
        next if area.abs < 1e-12 # upright
        f = plane(*face)
        ccw = area > 0 ? face : face.reverse
        sum = 0.0
        grid.near(box(face)).each do |gi|
          surface = ground_triangles[gi].map { |i| ground[i] }
          shared = overlap(ccw, surface)
          next if shared.size < 3
          g = plane(*surface)
          # Integral of min(face, ground), held above the base.
          sum += integrate(shared) { |p| height(g, p) - base }
          sum -= positive_part(shared) { |p| height(g, p) - height(f, p) }
          sum += positive_part(shared) { |p| base - height(f, p) }
        end
        total += area > 0 ? sum : -sum
      end
      total
    end

    # Earth moved to turn one surface into another: [cut, fill].
    def between(old_points, old_triangles, new_points, new_triangles)
      grid = Grid.new(old_points, old_triangles)
      cut = 0.0
      fill = 0.0
      new_triangles.each do |t|
        face = t.map { |i| new_points[i] }
        next if plan_area(*face) < 1e-12
        f = plane(*face)
        grid.near(box(face)).each do |i|
          before = old_triangles[i].map { |v| old_points[v] }
          shared = overlap(face, before)
          next if shared.size < 3
          g = plane(*before)
          cut += positive_part(shared) { |p| height(g, p) - height(f, p) }
          fill += positive_part(shared) { |p| height(f, p) - height(g, p) }
        end
      end
      [cut, fill]
    end

    # --- several solids together ---------------------------------------------------

    # Integral of the lowest of some linear functions, given as plane arrays.
    def integrate_lowest(polygon, planes, base)
      return integrate(polygon) { |p| height(planes[0], p) - base } if planes.size == 1
      planes.each_with_index.inject(0.0) do |sum, (f, i)|
        part = polygon
        planes.each_with_index do |g, j|
          next if i == j
          # Where two are level with each other, the first one counts.
          if part.all? { |p| (height(g, p) - height(f, p)).abs < 1e-10 }
            j < i ? part = [] : next
          else
            part = keep(part) { |p| height(g, p) - height(f, p) }
          end
          break if part.size < 3
        end
        part.size < 3 ? sum : sum + integrate(part) { |p| height(f, p) - base }
      end
    end

    # A closed mesh prepared for volume sums: its faces seen from above.
    class Solid
      attr_reader :faces, :box

      def initialize(mesh)
        points = mesh['points']
        @faces = mesh['triangles'].map do |t|
          corners = t.map { |i| points[i] }
          area = Earth.plan_area(*corners)
          next if area.abs < 1e-12 # upright
          { sign: area > 0 ? 1.0 : -1.0, plane: Earth.plane(*corners), box: Earth.box(corners),
            corners: (area > 0 ? corners : corners.reverse) }
        end.compact
        zs = points.map { |p| p[2] }
        @box = Earth.box(points) + [zs.min, zs.max]
      end

      def meets?(box)
        @box[0] < box[2] - 1e-7 && @box[2] > box[0] + 1e-7 && @box[1] < box[3] - 1e-7 && @box[3] > box[1] + 1e-7 &&
          @box[4] < box[5] - 1e-7 && @box[5] > box[4] + 1e-7
      end
    end

    # Volumes of combined solids inside the ground.
    class Sums
      LIMIT = 4000 # overlapping combinations looked at before giving up

      class TooMany < StandardError; end

      # base must lie below everything.
      def initialize(points, triangles, base, grid)
        @points = points
        @triangles = triangles
        @base = base
        @grid = grid
        @planes = {}
      end

      # Volume the solids take up together; where they overlap it counts once.
      def together(solids)
        @looked = 0
        solids.each_index.inject(0.0) { |sum, i| sum + grow([solids[i]], solids[i].box, solids, i) }
      end

      # Adds and takes away the overlaps of ever more solids.
      def grow(chosen, box, solids, last)
        raise TooMany if (@looked += 1) > LIMIT
        shared = common(chosen)
        return 0.0 if chosen.size > 1 && shared.abs < 1e-9
        ((last + 1)...solids.size).inject(chosen.size.odd? ? shared : -shared) do |sum, j|
          next sum unless solids[j].meets?(box)
          b = solids[j].box
          smaller = [[box[0], b[0]].max, [box[1], b[1]].max, [box[2], b[2]].min, [box[3], b[3]].min,
                     [box[4], b[4]].max, [box[5], b[5]].min]
          sum + grow(chosen + [solids[j]], smaller, solids, j)
        end
      end

      # Volume that lies in all of the solids and in the ground.
      def common(solids)
        solids[0].faces.inject(0.0) do |sum, f|
          sum + f[:sign] * under(f[:corners], f[:box], [f[:plane]], solids.drop(1))
        end
      end

      def under(polygon, box, planes, rest)
        return in_ground(polygon, planes) if rest.empty?
        rest[0].faces.inject(0.0) do |sum, f|
          b = f[:box]
          next sum if b[0] >= box[2] || b[2] <= box[0] || b[1] >= box[3] || b[3] <= box[1]
          part = clip(polygon, f[:corners])
          next sum if part.size < 3
          sum + f[:sign] * under(part, Earth.box(part), planes + [f[:plane]], rest.drop(1))
        end
      end

      def in_ground(polygon, planes)
        @grid.near(Earth.box(polygon)).inject(0.0) do |sum, i|
          corners = @triangles[i].map { |v| @points[v] }
          part = clip(polygon, corners)
          next sum if part.size < 3
          @planes[i] ||= Earth.plane(*corners)
          sum + Earth.integrate_lowest(part, planes + [@planes[i]], @base)
        end
      end

      def clip(polygon, corners)
        3.times do |k|
          a = corners[k]
          b = corners[(k + 1) % 3]
          polygon = Earth.keep(polygon) { |p| (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]) }
          return [] if polygon.size < 3
        end
        polygon
      end
    end
  end
end
