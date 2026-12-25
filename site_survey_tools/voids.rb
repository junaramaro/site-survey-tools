# encoding: UTF-8
# frozen_string_literal: true

# Voids: solids that cut a toposolid, such as footings and basements. A
# toposolid keeps its uncut ground and a list of the solids linked to it, so a
# cut can always be changed or taken away. Each entry of data['voids'] holds
#   'pid'      persistent id of the group or component
#   'role'     'stays'   in the ground for good: takes up room, is not backfilled
#              'removed' temporary or overcut: dug, then backfilled
#              'empty'   stays open inside, like a basement room or a tank
#   'open'     also dig away the ground above it
#   'working', 'slope'   extra room around it and run of the sides for each metre
#              of height (open only)
#   'over_side', 'over_under', 'over_fill'   overcut in metres, and what fills it:
#              'soil', 'concrete', 'lean' or 'gravel'
#   'keep_to'  elevation up to which it stays; what is above is taken away later
# and the results of the last update: 'state', 'dug', 'stays', 'overcut', 'depth'
# and 'sig', which tells whether the solid has changed since.
# data['show'] is 'dug' (the open holes) or 'filled' (the ground after backfilling).
module SiteSurveyTools
  module Voids
    MARK = 'void'
    # Marks on the user's own solids are kept apart from Builder::DICT: other
    # extensions, such as JNR Align & Distribute, take whatever has that one for
    # something this extension draws. See rule.md.
    MARKS = 'SiteSurveyVoid'
    # What JNR Text Editor writes on its texts, tags and symbols: never something to dig.
    NOTES = %w[TextTypes TT_TextEditor].freeze
    ROLES = %w[stays removed empty].freeze
    FILLS = %w[soil concrete lean gravel].freeze
    DEFAULTS = { 'role' => 'stays', 'open' => false, 'working' => 0.0, 'slope' => 0.0,
                 'over_side' => 0.0, 'over_under' => 0.0, 'over_fill' => 'soil', 'keep_to' => nil }.freeze

    module_function

    def dict
      Builder::DICT
    end

    def find(pid)
      entity = pid && Builder.model.find_entity_by_persistent_id(pid)
      entity && entity.valid? ? entity : nil
    end

    def container?(entity)
      entity.is_a?(Sketchup::Group) || entity.is_a?(Sketchup::ComponentInstance)
    end

    # Groups and components that are not made by this extension, and not a text.
    def candidate?(entity)
      container?(entity) && entity.get_attribute(dict, 'kind').nil? && entity.get_attribute(dict, 'owner_pid').nil? && !note?(entity)
    end

    def note?(entity)
      NOTES.any? { |name| entity.attribute_dictionary(name) || entity.definition.attribute_dictionary(name) }
    end

    def name_of(entity)
      return entity.name unless entity.name.to_s.empty?
      entity.is_a?(Sketchup::ComponentInstance) ? entity.definition.name : 'Solid'
    end

    # --- reading solids ----------------------------------------------------------

    # From the entity's parent to the ground's own coordinates.
    def into_ground(entity, group)
      group.transformation.inverse * entity.transformation
    end

    # Runs the block for the entity and everything nested in it that has faces.
    def each_part(entity, transformation, &block)
      entities = entity.definition.entities
      faces = entities.grep(Sketchup::Face)
      yield entity, faces, transformation unless faces.empty?
      entities.to_a.each do |e|
        each_part(e, transformation * e.transformation, &block) if container?(e)
      end
    end

    # The closed shells of a solid in metres, or nil if some part of it leaks.
    def shells(entity, group)
      found = []
      each_part(entity, into_ground(entity, group)) do |_, faces, tr|
        points = []
        triangles = []
        faces.each do |face|
          mesh = face.mesh(0)
          base = points.size
          (1..mesh.count_points).each do |i|
            p = mesh.point_at(i).transform(tr)
            points << [p.x.to_f / Builder::M, p.y.to_f / Builder::M, p.z.to_f / Builder::M]
          end
          mesh.polygons.each { |poly| triangles << poly.map { |i| base + i.abs - 1 } }
        end
        part = MeshCut.shells(points, triangles)
        return nil unless part
        found.concat(part)
      end
      found
    end

    # Changes when the solid is moved, resized or edited.
    def signature(entity, group)
      sum = [0.0, 0.0, 0.0]
      count = 0
      each_part(entity, into_ground(entity, group)) do |_, faces, tr|
        faces.each do |face|
          face.vertices.each do |v|
            p = v.position.transform(tr)
            count += 1
            # Weighted, so that points trading places also shows.
            [p.x, p.y, p.z].each_with_index { |c, k| sum[k] += c.to_f * (1 + (count % 7) * 0.1) }
          end
        end
      end
      ([count] + sum.map { |v| v.round(2) }).join('/')
    end

    # Why something is not solid, in a few words. Asks Solid Doctor if it is there.
    def diagnose(entity)
      return nil unless doctor?
      found = Hash.new(0)
      each_part(entity, Geom::Transformation.new) do |part, _, _|
        ::JNR::SolidDoctor::Analyzer.new(part.definition.entities).run.each do |issue|
          type = ::JNR::SolidDoctor::TYPES[issue.type]
          found[type ? type[:title] : issue.type.to_s] += 1
        end
      end
      found.map { |title, n| "#{n} x #{title}" }.join(', ')
    rescue StandardError # another version of Solid Doctor may work differently
      nil
    end

    def doctor?
      defined?(::JNR::SolidDoctor::Analyzer) && ::JNR::SolidDoctor.respond_to?(:open) ? true : false
    end

    # --- digging -----------------------------------------------------------------

    # Outline of the solids in plan: loops with the solid on their left.
    def footprint(meshes)
      count = Hash.new(0)
      place = {}
      area = 0.0
      meshes.each do |m|
        m['triangles'].each do |t|
          pts = t.map { |i| m['points'][i] }
          a = Earth.plan_area(*pts)
          next if a > -1e-9 # only faces that look down
          area -= a
          keys = pts.reverse.map { |p| k = [(p[0] * 1e4).round, (p[1] * 1e4).round]; place[k] ||= [p[0], p[1]]; k }
          keys.zip(keys.rotate).each { |e| count[e] += 1 }
        end
      end
      loops = chain(count.keys.reject { |a, b| count[[a, b]] <= count[[b, a]] })
      if loops
        loops = loops.map { |l| straighten(l.map { |k| place[k] }) }
        total = loops.inject(0.0) { |s, l| s + SurveyMath.signed_area(l, Array.new(l.size, 0.0)) }
        return whole(loops) if loops.all? { |l| l.size > 2 } && (total - area).abs < 1e-3 * area + 1e-6
      end
      [hull(place.values)] # parts above each other: dig around all of it
    end

    # The same without what lies inside something else, such as a column that is a
    # solid of its own on its footing.
    def whole(loops)
      turn = loops.map { |l| SurveyMath.signed_area(l, Array.new(l.size, 0.0)) }
      solid, open = loops.each_index.partition { |i| turn[i] > 0 }
      # How often a place is covered: a courtyard takes one away.
      cover = lambda do |p, but|
        solid.count { |i| i != but && Tin.inside?(p, loops[i]) } - open.count { |i| Tin.inside?(p, loops[i]) }
      end
      places = ->(i) { loops[i] + loops[i].each_cons(2).map { |a, b| [(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0] } }
      covered = solid.map { |i| places.call(i).count { |p| cover.call(p, i) > 0 } }
      return loops if covered.all?(&:zero?)
      kept = solid.each_index.reject { |k| covered[k] == places.call(solid[k]).size }.map { |k| solid[k] }
      return [hull(loops.flatten(1))] if kept.empty? || kept.any? { |i| places.call(i).any? { |p| (kept - [i]).any? { |j| Tin.inside?(p, loops[j]) } } }
      (kept + open).map { |i| loops[i] }
    end

    def chain(edges)
      nxt = {}
      edges.each do |a, b|
        return nil if nxt.key?(a)
        nxt[a] = b
      end
      loops = []
      until nxt.empty?
        at = nxt.keys.first
        ring = []
        while nxt.key?(at)
          ring << at
          at = nxt.delete(at)
        end
        return nil unless at == ring.first
        loops << ring
      end
      loops.empty? ? nil : loops
    end

    # Drops corners that lie on a straight line.
    def straighten(ring)
      ring.each_index.reject do |i|
        a = ring[i - 1]
        b = ring[i]
        c = ring[(i + 1) % ring.size]
        (Earth.plan_area(a, b, c) * 2.0).abs < 1e-4 * SurveyMath.distance(a, c)
      end.map { |i| ring[i] }
    end

    def hull(points)
      sorted = points.uniq.sort
      half = lambda do |list|
        list.each_with_object([]) do |p, out|
          out.pop while out.size > 1 && Earth.plan_area(out[-2], out[-1], p) <= 1e-9
          out << p
        end
      end
      half.call(sorted)[0...-1] + half.call(sorted.reverse)[0...-1]
    end

    # Moves a loop outward, away from the solid on its left.
    def offset(ring, distance)
      return ring if distance.zero?
      normals = ring.each_index.map do |i|
        a = ring[i]
        b = ring[(i + 1) % ring.size]
        d = SurveyMath.distance(a, b)
        [(b[1] - a[1]) / d, (a[0] - b[0]) / d]
      end
      ring.each_index.map do |i|
        m = normals[i - 1]
        n = normals[i]
        k = distance / [1.0 + m[0] * n[0] + m[1] * n[1], 0.15].max
        [ring[i][0] + (m[0] + n[0]) * k, ring[i][1] + (m[1] + n[1]) * k]
      end
    end

    # Closed mesh of the hole to dig: from z0 up to z1, wider by working space
    # and side slope.
    def pit(loops, z0, z1, working, slope)
      wide = working + slope * (z1 - z0)
      kept = loops.select do |ring|
        area = SurveyMath.signed_area(ring, Array.new(ring.size, 0.0))
        [offset(ring, working), offset(ring, wide)].all? do |r|
          SurveyMath.signed_area(r, Array.new(r.size, 0.0)) * area > 0 && !TopoEdit.crossed?(r)
        end
      end
      # The room around an odd shape runs into itself: dig around all of it.
      outer = loops.select { |ring| SurveyMath.signed_area(ring, Array.new(ring.size, 0.0)) > 0 }
      kept = [hull(loops.flatten(1))] unless outer.all? { |ring| kept.include?(ring) } && (outer.size == 1 || wide.zero?)
      low = kept.map { |r| offset(r, working) }
      high = kept.map { |r| offset(r, wide) }
      points = low.flatten(1).map { |p| p + [z0] } + high.flatten(1).map { |p| p + [z1] }
      n = points.size / 2
      triangles = cap(low).map { |a, b, c| [a, c, b] } + cap(high).map { |t| t.map { |i| i + n } }
      start = 0
      low.each do |ring|
        ring.each_index do |i|
          a = start + i
          b = start + (i + 1) % ring.size
          triangles << [a, b, b + n] << [a, b + n, a + n]
        end
        start += ring.size
      end
      raise MeshCut::Unclear unless MeshCut.closed?(triangles)
      MeshCut.mesh(points, triangles)
    end

    # Triangles filling the loops, holes left open.
    def cap(loops)
      points = loops.flatten(1)
      required = []
      start = 0
      loops.each do |ring|
        ring.each_index { |i| required << [start + i, start + (i + 1) % ring.size] }
        start += ring.size
      end
      Tin.triangulate(points, required).select do |t|
        middle = [t.inject(0.0) { |s, i| s + points[i][0] } / 3.0, t.inject(0.0) { |s, i| s + points[i][1] } / 3.0]
        loops.count { |ring| Tin.inside?(middle, ring) }.odd?
      end
    end

    # --- working out the cuts ------------------------------------------------------

    # Settings of an entry, also of one saved by version 2.1.0.
    def settings_of(row)
      return DEFAULTS.merge(row) if row.key?('role')
      entity = find(row['pid'])
      DEFAULTS.merge(row).merge('role' => entity && marked?(entity) ? 'empty' : 'stays')
    end

    # Reads every solid of a toposolid. Returns [rows, parts, base]. For each
    # entry, parts holds its meshes: 'hole' (all that is dug), 'solid' (what stays
    # or is kept empty) and 'fill' (overcut filled with something else than soil).
    def prepare(group, data)
      points = data['points']
      triangles = data['triangles']
      grid = Earth::Grid.new(points, triangles)
      rows = (data['voids'] || []).map { |v| settings_of(v) }
      solids = rows.map do |row|
        row.merge!('state' => 'missing', 'dug' => 0.0, 'stays' => 0.0, 'overcut' => 0.0, 'depth' => 0.0, 'sig' => nil)
        entity = find(row['pid'])
        next unless entity && entity.parent == group.parent
        row['name'] = name_of(entity)
        row['sig'] = signature(entity, group)
        found = shells(entity, group)
        row['state'] = found.nil? || found.empty? ? 'leaks' : 'outside'
        found = nil if found && (found.empty? || found.none? { |m| grid.near(Earth.box(m['points'])).any? })
        found
      end
      lowest = points.map { |p| p[2] }.min
      rows.each_with_index do |row, i|
        next unless solids[i]
        lowest = [lowest, solids[i].map { |m| m['points'].map { |p| p[2] }.min }.min - row['over_under']].min
      end
      base = lowest - data['thickness']
      sums = Earth::Sums.new(points, triangles, base, grid)

      parts = rows.each_with_index.map do |row, i|
        next unless solids[i]
        begin
          measure(row, solids[i], group, points, triangles, grid, sums)
        rescue MeshCut::Unclear
          row['state'] = 'failed'
          nil
        end
      end
      [rows, parts, base, sums]
    end

    def volume(sums, meshes)
      sums.together(meshes.map { |m| Earth::Solid.new(m) })
    end

    # Fills in the volumes of one entry and returns its meshes.
    def measure(row, meshes, group, points, triangles, grid, sums)
      pieces = apart(meshes).map do |shells|
        z0 = shells.map { |m| m['points'].map { |p| p[2] }.min }.min
        [footprint(shells), z0, step_above(shells)]
      end
      row['depth'] = pieces.map do |loops, z0, _|
        middle = Builder.centroid(loops[0])
        [Tin.elevation_at(middle[0], middle[1], points, triangles) - z0, 0.0].max
      end.max

      side = row['over_side']
      under = row['over_under']
      over = side > 0 || under > 0
      # The overcut reaches up to the first step, such as the top of a footing.
      bed = over ? pieces.map { |loops, z0, step| pit(loops, z0 - under, step, side, 0.0) } : []
      holes = if row['open']
                pieces.map { |loops, z0, _| hole(row, loops, z0 - under, points, triangles, grid) }.compact
              else
                meshes + bed
              end
      row['dug'] = volume(sums, holes)
      return nil if row['dug'] < 1e-6
      row['state'] = 'ok'
      row['overcut'] = over ? volume(sums, bed + meshes) - volume(sums, meshes) : 0.0
      solid = row['role'] == 'removed' ? [] : below_level(meshes, row['keep_to'], group)
      row['stays'] = solid.empty? ? 0.0 : volume(sums, solid)
      row['inside'] = row['open'] && row['role'] == 'stays' ? enclosed(solid, points, triangles) : 0.0
      { 'hole' => holes, 'solid' => solid, 'fill' => row['over_fill'] == 'soil' ? [] : bed }
    end

    # About how much room a solid has all around it on the level, like the inside of
    # a basement. It is dug, and counts as backfill unless something is drawn in it.
    def enclosed(meshes, points, triangles)
      corners = meshes.flat_map { |m| m['points'] }
      return 0.0 if corners.empty?
      box = Earth.box(corners)
      low, high = corners.map { |p| p[2] }.minmax
      high = [high, Tin.elevation_at((box[0] + box[2]) / 2.0, (box[1] + box[3]) / 2.0, points, triangles)].min
      return 0.0 if high <= low
      step = (high - low) / 16.0
      (0...16).inject(0.0) { |sum, i| sum + openings(meshes, low + step * (i + 0.4871)) * step }
    end

    # Area of the holes in a level section.
    def openings(meshes, z)
      place = {}
      edges = meshes.flat_map { |m| m['triangles'].map { |t| section(t.map { |i| m['points'][i] }, z) } }.compact.map do |ends|
        ends.map { |p| k = [(p[0] * 1e4).round, (p[1] * 1e4).round]; place[k] ||= p; k }
      end
      loops = chain(edges.reject { |a, b| a == b })
      return 0.0 unless loops
      loops.inject(0.0) { |sum, l| sum + [-SurveyMath.signed_area(l.map { |k| place[k] }, Array.new(l.size, 0.0)), 0.0].max }
    end

    # Where a triangle passes a level, with the solid on the left.
    def section(corners, z)
      up = corners.map { |p| p[2] > z }
      return nil if up.uniq.size == 1
      ends = corners.each_index.select { |i| up[i] != up[(i + 1) % 3] }.map do |i|
        a = corners[i]
        b = corners[(i + 1) % 3]
        t = (z - a[2]) / (b[2] - a[2])
        [up[i], [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]]
      end
      ends.sort_by { |down, _| down ? 0 : 1 }.map(&:last)
    end

    # Height of the lowest face that looks up.
    def step_above(meshes)
      meshes.flat_map do |m|
        m['triangles'].map do |t|
          pts = t.map { |i| m['points'][i] }
          Earth.plan_area(*pts) > 1e-6 ? pts.map { |p| p[2] }.min : nil
        end
      end.compact.min
    end

    # What is left of the meshes when everything above an elevation is taken away.
    def below_level(meshes, level, group)
      return meshes unless level
      z = level - Builder.elevation_of(ORIGIN.transform(group.transformation).z)
      meshes.map do |m|
        low, high = m['points'].map { |p| p[2] }.minmax
        next m if high <= z + 1e-6
        next nil if low >= z - 1e-6
        box = MeshCut.bounds(m['points'])
        ring = [[box[0][0] - 1.31, box[1][0] - 1.17], [box[0][1] + 1.23, box[1][0] - 1.41],
                [box[0][1] + 1.37, box[1][1] + 1.29], [box[0][0] - 1.19, box[1][1] + 1.33]]
        MeshCut.subtract(m.merge('tags' => [nil] * m['triangles'].size), pit([ring], z, high + 1.0, 0.0, 0.0))
      end.compact
    end

    # The open hole for one part of a solid, or nil if it does not reach the ground.
    def hole(row, loops, z0, points, triangles, grid)
      top = points.map { |p| p[2] }.max
      return nil if z0 >= top
      room = row['working'] + row['over_side']
      dug = pit(loops, z0, top + 0.5, room, row['slope'])
      # Only as high as the ground beside it needs, so that sloped sides stay small.
      near = grid.near(Earth.box(dug['points'])).flat_map { |i| triangles[i] }.map { |i| points[i][2] }.max
      return dug unless near && near < top - 0.5
      pit(loops, z0, [near, z0].max + 0.5, room, row['slope'])
    end

    # Groups the shells that are above or beside each other in plan.
    def apart(meshes)
      groups = []
      meshes.each do |m|
        box = Earth.box(m['points'])
        met, groups = groups.partition do |_, b|
          b[0] <= box[2] + 1e-3 && b[2] >= box[0] - 1e-3 && b[1] <= box[3] + 1e-3 && b[3] >= box[1] - 1e-3
        end
        all = met.flat_map(&:first) << m
        groups << [all, Earth.box(all.flat_map { |x| x['points'] })]
      end
      groups.map(&:first)
    end

    # Closed mesh of the uncut ground.
    def ground_mesh(points, triangles, base)
      n = points.size
      rim = Tin.rim_edges(triangles)
      MeshCut.mesh(points + points.map { |p| [p[0], p[1], base] },
                   triangles + triangles.map { |a, b, c| [a + n, c + n, b + n] } +
                   rim.flat_map { |a, b| [[a, a + n, b + n], [a, b + n, b]] },
                   [:top] * triangles.size + [:side] * (triangles.size + rim.size * 2))
    end

    # Cuts the ground. Returns [data with results, mesh].
    def cut(group, data)
      rows, parts, base, sums = prepare(group, data)
      ground = ground_mesh(data['points'], data['triangles'], base)
      filled = data['show'] == 'filled'
      cutters = parts.each_with_index.flat_map do |part, i|
        next [] unless part
        (filled ? part['solid'] + part['fill'] : part['hole']).map { |m| [i, m] }
      end
      tagged = cutters.map { |i, m| m.merge('tags' => [i] * m['triangles'].size) }
      mesh, failed = MeshCut.cut_all(ground, tagged)
      failed.each { |k| rows[cutters[k][0]]['state'] = 'failed' }
      holes = parts.compact.flat_map { |part| part['hole'] }.map { |m| Earth::Solid.new(m).box }
      [data.merge('voids' => rows, 'totals' => totals(rows, parts, sums), 'holes' => holes), mesh]
    end

    # Solids that stand in what is dug but are not in the list, so that nothing is
    # deducted for them: [{ 'pid', 'name', 'volume' }]. No volume if it leaks.
    def unlisted(group, data)
      listed = (data['voids'] || []).map { |v| v['pid'] }
      found = group.parent.entities.select do |e|
        candidate?(e) && !listed.include?(e.persistent_id) && !faces_camera?(e) && in_holes?(e, group, data['holes'] || [])
      end
      return [] if found.empty?
      key = [group.persistent_id, data.hash, found.map { |e| [e.persistent_id, signature(e, group)] }]
      return @unlisted[1] if @unlisted && @unlisted[0] == key
      @unlisted = [key, not_deducted(group, data, found)]
      @unlisted[1]
    end

    def faces_camera?(entity)
      entity.definition.respond_to?(:behavior) && entity.definition.behavior.always_face_camera?
    end

    def in_holes?(entity, group, holes)
      return false if holes.empty?
      box = entity.bounds
      back = group.transformation.inverse
      corners = [box.min, box.max].map(&:to_a).transpose.reduce { |a, b| a.product(b) }.map(&:flatten)
      points = corners.map { |c| Geom::Point3d.new(*c).transform(back).to_a.map { |v| v.to_f / Builder::M } }
      low, high = points.transpose.map(&:minmax).transpose
      holes.any? do |h|
        low[0] < h[2] - 0.001 && high[0] > h[0] + 0.001 && low[1] < h[3] - 0.001 && high[1] > h[1] + 0.001 &&
          low[2] < h[5] - 0.001 && high[2] > h[4] + 0.001
      end
    end

    def not_deducted(group, data, entities)
      _, parts, _, sums = prepare(group, data)
      parts = parts.compact
      solids = ->(meshes) { meshes.map { |m| Earth::Solid.new(m) } }
      dug = solids.call(parts.flat_map { |x| x['hole'] })
      taken = solids.call(parts.flat_map { |x| x['solid'] + x['fill'] })
      all_dug = sums.together(dug)
      all_taken = sums.together(taken)
      entities.map do |e|
        row = { 'pid' => e.persistent_id, 'name' => name_of(e), 'volume' => nil }
        meshes = shells(e, group)
        next row if meshes.nil? || meshes.empty?
        own = solids.call(meshes)
        size = sums.together(own)
        in_hole = all_dug + size - sums.together(dug + own)
        there = all_taken + size - sums.together(taken + own)
        row.merge('volume' => in_hole - there) if in_hole - there > 0.0005
      end.compact
    rescue Earth::Sums::TooMany
      entities.map { |e| { 'pid' => e.persistent_id, 'name' => name_of(e), 'volume' => nil } }
    end

    # Volumes of everything together. Soil in two holes is dug once, and room taken
    # by two solids is taken once.
    def totals(rows, parts, sums)
      used = rows.each_index.select { |i| parts[i] }
      solids = lambda do |key, &wanted|
        used.select { |i| wanted.nil? || wanted.call(rows[i]) }.flat_map { |i| parts[i][key] }.map { |m| Earth::Solid.new(m) }
      end
      dug = sums.together(solids.call('hole'))
      taken = solids.call('solid') { |r| r['role'] == 'stays' }
      result = { 'dug' => dug, 'stays' => sums.together(taken) }
      before = result['stays']
      add = lambda do |key, more|
        taken += more
        now = more.empty? ? before : sums.together(taken)
        result[key] = now - before
        before = now
      end
      # A room inside its walls counts before the overcut around them.
      add.call('empty', solids.call('solid') { |r| r['role'] == 'empty' })
      (FILLS - ['soil']).each { |fill| add.call(fill, solids.call('fill') { |r| r['over_fill'] == fill }) }
      result.merge('backfill' => [dug - before, 0.0].max)
    rescue Earth::Sums::TooMany
      nil
    end

    # --- the list of a toposolid -----------------------------------------------------

    def changed?(group, row)
      entity = find(row['pid'])
      entity = nil unless entity && entity.parent == group.parent
      now = entity && signature(entity, group)
      now != row['sig']
    end

    # --- how a void looks ----------------------------------------------------------

    def marked?(entity)
      mark_of(entity) ? true : false
    end

    # Up to version 3.7.0 the mark was in Builder::DICT.
    def mark_of(entity)
      entity.get_attribute(MARKS, MARK) || entity.get_attribute(dict, MARK)
    end

    # Moves marks of older versions, so that other extensions leave the solid alone.
    def tidy_mark(entity)
      return unless entity && entity.valid? && entity.attribute_dictionary(dict) && candidate?(entity)
      old = entity.get_attribute(dict, MARK)
      entity.set_attribute(MARKS, MARK, old) if old
      drop_old_mark(entity)
    end

    # The dictionary goes as well, unless there is something else in it.
    def drop_old_mark(entity)
      entity.delete_attribute(dict, MARK)
      left = entity.attribute_dictionary(dict)
      entity.delete_attribute(dict) if left && left.keys.empty?
    end

    # A void only cuts: see-through, on its own tag and without a shadow.
    def mark(entity)
      return if marked?(entity)
      before = { 'material' => entity.material && entity.material.name, 'tag' => entity.layer && entity.layer.name,
                 'shadow' => entity.casts_shadows? }
      entity.set_attribute(MARKS, MARK, JSON.generate(before))
      glass = Builder.material('Survey Void', [230, 120, 40])
      glass.alpha = 0.3
      entity.material = glass
      entity.layer = Builder.tag('Survey - Voids', [230, 120, 40])
      entity.casts_shadows = false
    end

    def unmark(entity)
      text = mark_of(entity)
      return unless text
      before = JSON.parse(text)
      entity.material = before['material'] && Builder.model.materials[before['material']]
      tag = before['tag'] && Builder.model.layers[before['tag']]
      entity.layer = tag if tag
      entity.casts_shadows = before['shadow'] != false
      entity.delete_attribute(MARKS)
      drop_old_mark(entity)
    end

    # --- drawing voids ---------------------------------------------------------------

    # Highest ground under a plan outline (points in the ground's own metres).
    def highest(data, ring)
      points = data['points']
      triangles = data['triangles']
      heights = ring.map { |x, y| Tin.elevation_at(x, y, points, triangles) }
      box = Earth.box(ring)
      heights.concat(points.select { |p| p[0].between?(box[0], box[2]) && p[1].between?(box[1], box[3]) && Tin.inside?(p, ring) }.map { |p| p[2] })
      heights.max
    end

    # Makes a group with upright sides between two heights (all in metres, in the
    # ground's own coordinates).
    def box(group, ring, bottom, top, name)
      raise ArgumentError, 'The bottom of the void must be below the ground' if top - bottom < 0.001
      m = Builder::M
      made = group.parent.entities.add_group
      low, high = [bottom, top].map { |z| ring.map { |x, y| Geom::Point3d.new(x * m, y * m, z * m) } }
      made.entities.add_face(low.reverse)
      made.entities.add_face(high)
      ring.each_index do |i|
        j = (i + 1) % ring.size
        made.entities.add_face([low[i], low[j], high[j], high[i]])
      end
      if ring.size > 12 # a circle: smooth its sides
        made.entities.grep(Sketchup::Edge).each do |e|
          next if (e.start.position.z.to_f - e.end.position.z.to_f).abs < 1e-3
          e.soft = true
          e.smooth = true
        end
      end
      made.transform!(group.transformation)
      made.name = name
      made
    end

    # Moves the underside of a solid so that it lies this much deeper.
    def deepen(entity, group, extra)
      return if extra.abs < 1e-6
      entity.make_unique if entity.respond_to?(:make_unique)
      corners = entity.definition.entities.grep(Sketchup::Face).flat_map(&:vertices).uniq
      raise ArgumentError, 'Edit the depth of this one in the model: it has parts inside it' if corners.empty?
      tr = into_ground(entity, group)
      height = ->(v) { v.position.transform(tr).z.to_f }
      low = corners.map(&height).min
      bottom = corners.select { |v| height.call(v) - low < 0.01 }
      upper = corners.map(&height).select { |z| z - low >= 0.01 }.min
      if upper.nil? || low - extra * Builder::M > upper - 0.1
        raise ArgumentError, 'That depth would turn the void inside out'
      end
      back = tr.inverse
      a = Geom::Point3d.new(0, 0, 0).transform(back)
      b = Geom::Point3d.new(0, 0, -extra * Builder::M).transform(back)
      move = Geom::Vector3d.new(b.x.to_f - a.x.to_f, b.y.to_f - a.y.to_f, b.z.to_f - a.z.to_f)
      entity.definition.entities.transform_entities(Geom::Transformation.translation(move), bottom)
    end
  end
end
