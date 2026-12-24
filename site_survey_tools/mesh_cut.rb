# encoding: UTF-8
# frozen_string_literal: true

# Cuts closed triangle meshes out of another closed mesh. Pure Ruby.
# A mesh is { 'points' => [[x, y, z]], 'triangles' => [[a, b, c]], 'tags' => [] }
# with triangles facing outward.
#
# Every new point is named after the edge and the triangle that cross there, so
# neighbouring triangles always agree on it and the result has no cracks.
module SiteSurveyTools
  module MeshCut
    # The meshes touch in a way that cannot be told apart from crossing.
    class Unclear < StandardError; end

    # Metres. Every cutter grows a little, so that flush faces cut cleanly. Solids
    # that touch grow by different amounts: no two faces then nearly coincide,
    # which is what makes cutting go wrong.
    GROW = 0.0008
    STEP = 0.0006
    NUDGE = 0.0001

    module_function

    # --- preparing ---------------------------------------------------------------

    # Joins equal points, drops empty triangles and turns all triangles outward.
    # Returns the separate closed shells of a triangle soup, or nil if it leaks.
    def shells(points, triangles, tol = 1e-6)
      number = {}
      kept = []
      map = points.map do |p|
        key = p.map { |v| (v / tol).round }
        number[key] ||= (kept << p; kept.size - 1)
      end
      tris = triangles.map { |t| t.map { |i| map[i] } }.reject { |t| t.uniq.size < 3 }
      return nil if tris.empty?
      sides = Hash.new { |h, k| h[k] = [] }
      tris.each_with_index { |t, i| 3.times { |k| sides[[t[k], t[(k + 1) % 3]].minmax] << i } }
      return nil if sides.values.any? { |l| l.size != 2 }

      seen = {}
      found = []
      tris.each_index do |start|
        next if seen[start]
        seen[start] = true
        shell = [start]
        queue = [start]
        until queue.empty?
          i = queue.shift
          3.times do |k|
            a = tris[i][k]
            b = tris[i][(k + 1) % 3]
            j = sides[[a, b].minmax].find { |x| x != i }
            next if j.nil? || seen[j]
            # The neighbour must run along the shared side the other way.
            n = tris[j]
            tris[j] = n.reverse if [[n[0], n[1]], [n[1], n[2]], [n[2], n[0]]].include?([a, b])
            seen[j] = true
            shell << j
            queue << j
          end
        end
        found << shell.map { |f| tris[f] }
      end
      found.map do |shell|
        shell = shell.map(&:reverse) if Earth.mesh_volume(kept, shell) < 0
        mesh(*Tin.compact(kept, shell))
      end
    end

    def mesh(points, triangles, tags = nil)
      { 'points' => points, 'triangles' => triangles, 'tags' => tags || Array.new(triangles.size) }
    end

    def closed?(triangles)
      count = Hash.new(0)
      triangles.each { |a, b, c| [[a, b], [b, c], [c, a]].each { |e| count[e] += 1 } }
      count.all? { |(a, b), n| n == 1 && count.key?([b, a]) }
    end

    def bounds(points)
      (0..2).map { |k| points.map { |p| p[k] }.minmax }
    end

    def boxes_meet?(one, two, gap = 0.01)
      (0..2).all? { |k| one[k][0] <= two[k][1] + gap && two[k][0] <= one[k][1] + gap }
    end

    # How much each cutter grows.
    def growth(boxes)
      levels = []
      boxes.each_with_index do |box, i|
        taken = (0...i).select { |j| boxes_meet?(box, boxes[j]) }.map { |j| levels[j] }
        levels << (0..i).find { |l| !taken.include?(l) }
      end
      levels.map { |l| GROW + STEP * l }
    end

    # Slightly larger, and off by a hair so that nothing lines up exactly.
    def grown(points, seed, grow = GROW, nudge_by = NUDGE)
      rng = Random.new(seed)
      nudge = Array.new(3) { (rng.rand - 0.5) * nudge_by }
      box = bounds(points)
      points.map do |p|
        (0..2).map do |k|
          low, high = box[k]
          middle = (low + high) / 2.0
          scale = 1.0 + 2.0 * grow / [high - low, 1e-6].max
          middle + (p[k] - middle) * scale + nudge[k]
        end
      end
    end

    # --- cutting -----------------------------------------------------------------

    # Cuts each of the meshes in cutters out of body. New faces get the tag of
    # their cutter. Returns [mesh, positions of the cutters that failed].
    def cut_all(body, cutters)
      best = nil
      5.times do |round|
        made, failed = cut_once(body, cutters, round)
        flaws = failed.size * 1000 + Cleaner.new(made).flaws
        best = [flaws, made, failed] if best.nil? || flaws < best[0]
        break if flaws.zero?
      end
      best[1, 2]
    end

    def cut_once(body, cutters, round)
      failed = []
      boxes = cutters.map { |c| bounds(c['points']) }
      grow = growth(boxes)
      waiting = cutters.each_with_index.map { |c, i| [c, i, boxes[i], grow[i]] }
      until waiting.empty?
        # Cutters that are clear of each other go together, which is faster.
        batch = []
        waiting = waiting.reject do |item|
          next false if batch.any? { |other| boxes_meet?(item[2], other[2]) }
          batch << item
        end
        body = cut_batch(body, batch, failed, round * 97)
      end
      [body, failed.sort]
    end

    def cut_batch(body, batch, failed, seed)
      12.times do |try|
        begin
          return tidy(subtract(body, merged(batch, try, seed)))
        rescue Unclear
          next
        end
      end
      if batch.size == 1
        failed << batch[0][1]
        return body
      end
      batch.inject(body) { |b, item| cut_batch(b, [item], failed, seed) }
    end

    def merged(batch, try, seed)
      points = []
      triangles = []
      tags = []
      batch.each do |cutter, i, _, grow|
        base = points.size
        points.concat(grown(cutter['points'], i * 31 + try * 1009 + 7 + seed, grow, NUDGE * (1.0 + try * 0.25)))
        triangles.concat(cutter['triangles'].map { |t| t.map { |v| v + base } })
        tags.concat(cutter['tags'])
      end
      mesh(points, triangles, tags)
    end

    def subtract(a, b)
      work = Work.new(a, b)
      work.run
    end

    # Removes edges and triangles too fine for SketchUp, which joins points
    # 0.025 mm apart and drops flat faces. Each step is only taken if it keeps
    # the mesh closed and folds nothing over.
    def tidy(mesh)
      Cleaner.new(mesh).run
    end

    # Merges short edges away and flips flat triangles.
    class Cleaner
      SHORT = 0.00006 # metres
      LOW = 0.00004

      def initialize(mesh)
        @mesh = mesh
        @points = mesh['points']
        @tris = mesh['triangles'].map(&:dup)
        @tags = mesh['tags'].dup
      end

      # How many triangles SketchUp might drop.
      def flaws
        @tris.count { |t| fine?(t) }
      end

      def run
        waiting = @tris.each_index.select { |i| fine?(@tris[i]) }
        return @mesh if waiting.empty?
        @at = Hash.new { |h, k| h[k] = {} } # point => positions of its triangles
        @tris.each_with_index { |t, i| t.each { |v| @at[v][i] = true } }
        8.times do |round|
          changed = false
          waiting.each { |i| changed = true if @tris[i] && fine?(@tris[i]) && improve(i, round > 1) }
          break unless changed
          waiting = @tris.each_index.select { |i| @tris[i] && fine?(@tris[i]) }
          break if waiting.empty?
        end
        kept = @tris.each_index.select { |i| @tris[i] }
        points, triangles = Tin.compact(@points, kept.map { |i| @tris[i] })
        MeshCut.closed?(triangles) ? MeshCut.mesh(points, triangles, kept.map { |i| @tags[i] }) : @mesh
      end

      def fine?(t)
        lengths = sides(t).map { |a, b| distance(a, b) }
        lengths.min < SHORT || size(normal(t)) / lengths.max < LOW
      end

      # settle: two flat triangles can turn into each other for ever; then a corner
      # moves by no more than the cutters grew.
      def improve(i, settle = false)
        t = @tris[i]
        a, b = sides(t).min_by { |s| distance(*s) }
        close = -> { merge(a, b) || merge(b, a) }
        return close.call if distance(a, b) < SHORT
        near = distance(a, b) < GROW * 4
        (settle && near && close.call) || flip(i) || (near && close.call)
      end

      # Moves point u onto v.
      def merge(u, v)
        shared = @at[u].keys & @at[v].keys
        return false unless shared.size == 2
        # Any other common neighbour would leave two triangles back to back.
        around = ->(p) { @at[p].keys.flat_map { |i| @tris[i] }.uniq - [u, v] }
        tips = shared.flat_map { |i| @tris[i] }.uniq - [u, v]
        return false unless (around.call(u) & around.call(v)).sort == tips.sort
        moved = @at[u].keys - shared
        fits = moved.all? { |i| same_way?(@tris[i], @tris[i].map { |p| p == u ? v : p }) }
        return false unless fits
        shared.each { |i| remove(i) }
        moved.each { |i| replace(i, @tris[i].map { |p| p == u ? v : p }) }
        @at.delete(u)
        true
      end

      # Joins a flat triangle into the one behind its longest side.
      def flip(i)
        t = @tris[i]
        c, a = sides(t).max_by { |s| distance(*s) }
        b = (t - [a, c]).first
        j = (@at[a].keys & @at[c].keys).find { |k| k != i }
        return false unless j
        d = (@tris[j] - [a, c]).first
        return false if d == b || !(@at[b].keys & @at[d].keys).empty?
        one = [a, b, d]
        two = [b, c, d]
        return false unless same_way?(@tris[j], one) && same_way?(@tris[j], two)
        @tags[i] = @tags[j]
        replace(i, one)
        replace(j, two)
        true
      end

      # A flat triangle has no direction to lose.
      def same_way?(old, new)
        m = normal(old)
        n = normal(new)
        longest = sides(old).map { |s| distance(*s) }.max
        return true if size(m) / longest < LOW
        dot = m[0] * n[0] + m[1] * n[1] + m[2] * n[2]
        dot >= -1e-6 * size(m) * size(n) && (dot > 0.9 * size(m) * size(n) || fine?(new))
      end

      def remove(i)
        @tris[i].each { |v| @at[v].delete(i) }
        @tris[i] = nil
      end

      def replace(i, t)
        @tris[i].each { |v| @at[v].delete(i) }
        @tris[i] = t
        t.each { |v| @at[v][i] = true }
      end

      def sides(t)
        [[t[0], t[1]], [t[1], t[2]], [t[2], t[0]]]
      end

      def distance(a, b)
        p = @points[a]
        q = @points[b]
        Math.sqrt((p[0] - q[0])**2 + (p[1] - q[1])**2 + (p[2] - q[2])**2)
      end

      def normal(t)
        a, b, c = t.map { |v| @points[v] }
        x = [b[0] - a[0], b[1] - a[1], b[2] - a[2]]
        y = [c[0] - a[0], c[1] - a[1], c[2] - a[2]]
        [x[1] * y[2] - x[2] * y[1], x[2] * y[0] - x[0] * y[2], x[0] * y[1] - x[1] * y[0]]
      end

      def size(v)
        Math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])
      end
    end

    # One subtraction.
    class Work
      def initialize(a, b)
        @a = a
        @b = b
        @shift = a['points'].size
        @points = a['points'] + b['points'] # b's points are numbered after a's
        @ta = a['triangles']
        @tb = b['triangles'].map { |t| t.map { |v| v + @shift } }
        @names = {}  # [edge, triangle] => point number, or false if they miss
        @sides = {}  # cached signs
        @on_edge = Hash.new { |h, k| h[k] = {} }  # edge => { point => position along it }
        @inside = Hash.new { |h, k| h[k] = {} }   # triangle => { point => true }
        @lines = Hash.new { |h, k| h[k] = [] }    # triangle => [[point, point]]
      end

      def run
        first = @points.size
        cross_all
        join_crossings(first)
        faces_a, tags_a = split(@ta, :a, @a['tags'])
        faces_b, tags_b = split(@tb, :b, @b['tags'])
        walls = {}
        @lines.each_value { |l| l.each { |s| walls[s.minmax] = true } }
        keep_a = choose(faces_a, walls) { |p| !inside?(p, @b, @tb) }
        keep_b = choose(faces_b, walls) { |p| inside?(p, @a, @ta) }
        triangles = keep_a.map { |i| faces_a[i] } + keep_b.map { |i| faces_b[i].reverse }
        tags = keep_a.map { |i| tags_a[i] } + keep_b.map { |i| tags_b[i] }
        raise Unclear if triangles.empty? || !MeshCut.closed?(triangles)
        points, triangles = Tin.compact(@points, triangles)
        MeshCut.mesh(points, triangles, tags)
      end

      # --- where the meshes cross ------------------------------------------------

      def cross_all
        grid = Earth::Grid.new(@points, @ta)
        @tb.each_with_index do |tb, j|
          pb = tb.map { |v| @points[v] }
          low, high = pb.map { |p| p[2] }.minmax
          grid.near(Earth.box(pb)).each do |i|
            zs = @ta[i].map { |v| @points[v][2] }
            next if zs.max < low || zs.min > high
            cross(i, @ta[i], j, tb)
          end
        end
      end

      def cross(i, ta, j, tb)
        ends = []
        edges(ta).each do |e|
          n = meet(e, tb)
          next unless n
          ends << n
          @inside[[:b, j]][n] = true
        end
        edges(tb).each do |e|
          n = meet(e, ta)
          next unless n
          ends << n
          @inside[[:a, i]][n] = true
        end
        return if ends.empty?
        raise Unclear unless ends.size == 2
        @lines[[:a, i]] << ends
        @lines[[:b, j]] << ends
      end

      SAME = 2e-6 # metres; crossings closer than this are one point

      # Edges that meet in a corner can cross a face almost at the same spot.
      # Such points become one everywhere at once, so nothing opens up.
      def join_crossings(first)
        cells = Hash.new { |h, k| h[k] = [] }
        stand_in = {}
        (first...@points.size).each do |n|
          p = @points[n]
          x, y, z = p.map { |v| (v / SAME).floor }
          near = nil
          (-1..1).each { |a| (-1..1).each { |b| (-1..1).each { |c|
            next if near || !cells.key?([x + a, y + b, z + c])
            near = cells[[x + a, y + b, z + c]].find { |m| (0..2).all? { |k| (@points[m][k] - p[k]).abs < SAME } }
          } } }
          near ? stand_in[n] = near : cells[[x, y, z]] << n
        end
        return if stand_in.empty?
        swap = ->(n) { stand_in[n] || n }
        @on_edge.each_key { |e| @on_edge[e] = @on_edge[e].each_with_object({}) { |(n, f), h| h[swap.call(n)] ||= f } }
        @inside.each_key { |t| @inside[t] = @inside[t].each_with_object({}) { |(n, _), h| h[swap.call(n)] = true } }
        @lines.each_key do |t|
          @lines[t] = @lines[t].map { |l| l.map { |n| swap.call(n) } }.reject { |a, b| a == b }
        end
      end

      def edges(t)
        [[t[0], t[1]].minmax, [t[1], t[2]].minmax, [t[2], t[0]].minmax]
      end

      # Number of the point where an edge goes through a triangle, or false.
      def meet(edge, t)
        key = [edge, t]
        return @names[key] if @names.key?(key)
        @names[key] = find(edge, t)
      end

      def find(edge, t)
        u, v = edge
        side_u = volume(t[0], t[1], t[2], u)
        side_v = volume(t[0], t[1], t[2], v)
        return false if (side_u > 0) == (side_v > 0)
        around = [side_of(edge, t[0], t[1]), side_of(edge, t[1], t[2]), side_of(edge, t[2], t[0])]
        return false unless around.uniq.size == 1
        f = side_u / (side_u - side_v)
        p = @points[u]
        q = @points[v]
        @points << [p[0] + (q[0] - p[0]) * f, p[1] + (q[1] - p[1]) * f, p[2] + (q[2] - p[2]) * f]
        n = @points.size - 1
        @on_edge[edge][n] = f
        n
      end

      # Which side of p-q the edge passes; the same answer from both triangles
      # that share p-q.
      def side_of(edge, p, q)
        key = p < q ? [edge, p, q] : [edge, q, p]
        @sides[key] = volume(edge[0], edge[1], key[1], key[2]) > 0 unless @sides.key?(key)
        p < q ? @sides[key] : !@sides[key]
      end

      def volume(i, j, k, l)
        a = @points[i]
        b = @points[j]
        c = @points[k]
        d = @points[l]
        bx = b[0] - a[0]
        by = b[1] - a[1]
        bz = b[2] - a[2]
        cx = c[0] - a[0]
        cy = c[1] - a[1]
        cz = c[2] - a[2]
        dx = d[0] - a[0]
        dy = d[1] - a[1]
        dz = d[2] - a[2]
        bx * (cy * dz - cz * dy) - by * (cx * dz - cz * dx) + bz * (cx * dy - cy * dx)
      end

      # --- splitting the crossed triangles -----------------------------------------

      def split(triangles, side, tags)
        out = []
        out_tags = []
        triangles.each_with_index do |t, i|
          key = [side, i]
          pieces = @lines.key?(key) || edges(t).any? { |e| @on_edge.key?(e) } ? pieces_of(t, key) : [t]
          pieces.each do |piece|
            next if piece.uniq.size < 3
            out << piece
            out_tags << tags[i]
          end
        end
        [out, out_tags]
      end

      # Divides one triangle along the lines that cross it.
      def pieces_of(t, key)
        borders = 3.times.map do |k|
          a = t[k]
          b = t[(k + 1) % 3]
          on = @on_edge.key?([a, b].minmax) ? @on_edge[[a, b].minmax].sort_by { |_, f| f } : []
          a > b ? on.reverse.map { |n, f| [n, 1.0 - f] } : on
        end
        corners = t.dup
        3.times do |k|
          # A tip cut off right at the corner: the cut takes the corner's place.
          next if borders[k].empty? || borders[k - 1].empty? || borders[k][0][0] != borders[k - 1][-1][0]
          corners[k] = borders[k].shift[0]
          borders[k - 1].pop
        end
        return [] if corners.uniq.size < 3
        spots = []
        borders.each_with_index { |list, k| list.each { |_, f| spots << [k, f] } }
        borders = borders.map { |list| list.map(&:first) }
        names = corners + borders.flatten
        inner = @inside.key?(key) ? @inside[key].keys - names : []
        raise Unclear unless names.uniq.size == names.size
        names.concat(inner)
        px, py = flatten(t, names, spots)
        number = {}
        names.each_with_index { |n, i| number[n] = i }

        plan = Division.new(px, py)
        3.times do |k|
          at = number[corners[k]]
          borders[k].each do |n|
            plan.split_edge(at, number[corners[(k + 1) % 3]], number[n])
            at = number[n]
          end
        end
        inner.each { |n| plan.add(number[n]) }
        lines = @lines.key?(key) ? @lines[key].map { |s| s.map { |n| number[n] } } : []
        plan.require_lines(lines).map { |piece| piece.map { |i| names[i] } }
      end

      # Positions in the plane of the triangle, about 1 in size. spots tells where
      # the points after the corners lie on its sides, so that they end up on
      # them exactly.
      def flatten(t, names, spots)
        o, b, c = t.map { |v| @points[v] }
        u = (0..2).map { |k| b[k] - o[k] }
        w = (0..2).map { |k| c[k] - o[k] }
        length = Math.sqrt(dot(u, u))
        raise Unclear if length < 1e-9
        u = u.map { |v| v / length }
        along = dot(w, u)
        w = (0..2).map { |k| w[k] - u[k] * along }
        height = Math.sqrt(dot(w, w))
        raise Unclear if height < 1e-9
        w = w.map { |v| v / height }
        # Stretching a thin triangle to full height keeps its points apart.
        px = []
        py = []
        names.each do |n|
          p = @points[n]
          d = (0..2).map { |k| p[k] - o[k] }
          px << dot(d, u) / length
          py << dot(d, w) / height
        end
        px[0] = py[0] = py[1] = 0.0
        px[1] = py[2] = 1.0
        spots.each_with_index do |(side, f), i|
          s = side
          e = (side + 1) % 3
          px[3 + i] = px[s] + (px[e] - px[s]) * f
          py[3 + i] = py[s] + (py[e] - py[s]) * f
        end
        [px, py]
      end

      def dot(a, b)
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      end

      # --- keeping the right pieces --------------------------------------------------

      # Pieces that touch without a cut line between them are on the same side,
      # so one test decides for all of them.
      def choose(faces, walls)
        owner = {}
        faces.each_with_index { |t, i| [[t[0], t[1]], [t[1], t[2]], [t[2], t[0]]].each { |e| owner[e] = i } }
        seen = Array.new(faces.size)
        kept = []
        faces.each_index do |start|
          next if seen[start]
          seen[start] = true
          part = [start]
          at = 0
          while at < part.size
            t = faces[part[at]]
            at += 1
            [[t[0], t[1]], [t[1], t[2]], [t[2], t[0]]].each do |a, b|
              next if !walls.empty? && walls.key?(a < b ? [a, b] : [b, a])
              j = owner[[b, a]]
              next if j.nil? || seen[j]
              seen[j] = true
              part << j
            end
          end
          best = part.first(300).max_by { |i| size_of(faces[i]) }
          kept.concat(part) if yield middle(faces[best])
        end
        kept
      end

      def middle(t)
        (0..2).map { |k| (@points[t[0]][k] + @points[t[1]][k] + @points[t[2]][k]) / 3.0 }
      end

      def size_of(t)
        a, b, c = t.map { |v| @points[v] }
        u = (0..2).map { |k| b[k] - a[k] }
        v = (0..2).map { |k| c[k] - a[k] }
        x = u[1] * v[2] - u[2] * v[1]
        y = u[2] * v[0] - u[0] * v[2]
        z = u[0] * v[1] - u[1] * v[0]
        x * x + y * y + z * z
      end

      # Counts the faces straight above the point.
      def inside?(p, _mesh, triangles)
        above = 0
        triangles.each do |t|
          a = @points[t[0]]
          b = @points[t[1]]
          c = @points[t[2]]
          next if a[2] < p[2] && b[2] < p[2] && c[2] < p[2]
          hit = false
          [[a, b], [b, c], [c, a]].each do |s, e|
            next if (s[1] > p[1]) == (e[1] > p[1])
            hit = !hit if p[0] < (e[0] - s[0]) * (p[1] - s[1]) / (e[1] - s[1]) + s[0]
          end
          next unless hit
          above += 1 if Earth.height(Earth.plane(a, b, c), p) > p[2]
        end
        above.odd?
      end
    end

    # A triangle being divided into smaller ones.
    class Division
      EPS = 1e-13

      def initialize(px, py)
        @px = px
        @py = py
        @apex = {}
        put(0, 1, 2)
      end

      def put(a, b, c)
        @apex[[a, b]] = c
        @apex[[b, c]] = a
        @apex[[c, a]] = b
      end

      def take(a, b, c)
        @apex.delete([a, b])
        @apex.delete([b, c])
        @apex.delete([c, a])
      end

      # Puts point n on the edge a-b.
      def split_edge(a, b, n)
        [[a, b], [b, a]].each do |s, e|
          c = @apex[[s, e]]
          next unless c
          take(s, e, c)
          put(s, n, c)
          put(n, e, c)
        end
      end

      def add(n)
        best = nil
        each do |a, b, c|
          x, y, z = [[a, b], [b, c], [c, a]].map { |s, e| Tin.cross2(@px, @py, s, e, n) }
          low = [x, y, z].min
          best = [low, a, b, c, [x, y, z]] if best.nil? || low > best[0]
          break if low > EPS
        end
        low, a, b, c, all = best
        raise Unclear if low < -1e-9
        if low > EPS
          take(a, b, c)
          put(a, b, n)
          put(b, c, n)
          put(c, a, n)
        else
          s, e = [[a, b], [b, c], [c, a]][all.index(low)]
          raise Unclear unless @apex[[e, s]] # on the rim, which already has its points
          split_edge(s, e, n)
        end
      end

      def each
        return to_enum(:each) unless block_given?
        @apex.to_a.each { |(a, b), c| yield a, b, c if a < b && a < c }
      end

      def require_lines(lines)
        result = Tin.require_edges(each.to_a, lines, @px, @py, EPS)
        have = {}
        result.each { |a, b, c| [[a, b], [b, c], [c, a]].each { |e| have[e.minmax] = true } }
        raise Unclear unless lines.all? { |l| have[l.minmax] }
        result
      end
    end
  end
end
