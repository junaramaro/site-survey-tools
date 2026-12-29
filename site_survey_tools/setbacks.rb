# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # The part of a lot that can be built on, and strips that others may use. Pure geometry
  # in metres.
  module Setbacks
    NEAR = 0.003 # metres that the result may be off

    module_function

    # Which side is what, seen from the road side: { side => 'front', 'rear' or 'side' }.
    # Sides that nearly look at the road are front too, as in a bent or curved road side.
    def kinds(pieces, front)
      ways = pieces.group_by { |_, _, i| i }.map { |i, list| [i, SurveyMath.azimuth(list.first[0], list.last[1])] }.to_h
      road = ways[front] || raise(ArgumentError, 'Click the road side of the lot')
      order = ways.keys
      ways.map do |i, way|
        off = ((way - road + 180.0) % 360.0 - 180.0).abs
        beside = (order.index(i) - order.index(front)).abs
        beside = [beside, order.size - beside].min
        [i, off < 30.0 && beside <= 1 ? 'front' : off > 135.0 ? 'rear' : 'side']
      end.to_h
    end

    # The outline that stays when every side moves in by its own distance.
    # pieces: see Plots.pieces. far: { side => metres }
    def inset(pieces, far)
      too_big = 'There is nothing left to build on. Make the setbacks smaller.'
      edges = pieces.map { |a, b, i| { a: a, b: b, way: unit(a, b), far: far[i].to_f } }
      ring = nil
      loop do
        raise ArgumentError, too_big if edges.size < 3
        corners = edges.each_index.map { |k| corner(edges[k - 1], edges[k]) }
        long = edges.each_index.map do |k|
          a = corners[k].last
          b = corners[(k + 1) % edges.size].first
          (b[0] - a[0]) * edges[k][:way][0] + (b[1] - a[1]) * edges[k][:way][1]
        end
        worst = long.each_index.min_by { |k| long[k] }
        if long[worst] >= -1e-7
          ring = corners.flatten(1)
          break
        end
        edges.delete_at(worst) # squeezed out between its neighbours
      end
      ring = ring.each_with_object([]) { |p, out| out << p if out.empty? || SurveyMath.distance(out.last, p) > 1e-6 }
      ring.pop if ring.size > 1 && SurveyMath.distance(ring.first, ring.last) <= 1e-6
      raise ArgumentError, too_big if ring.size < 3 || SurveyMath.signed_area(ring, [0.0] * ring.size) < 0.01
      raise ArgumentError, 'These setbacks do not fit in the shape of this lot. Make them smaller.' unless right?(ring, pieces, far)
      ring
    end

    def unit(a, b)
      long = SurveyMath.distance(a, b)
      [(b[0] - a[0]) / long, (b[1] - a[1]) / long]
    end

    # Where two moved sides meet: one corner, or two when they run on in one line with
    # different distances.
    def corner(before, after)
      p = moved(before)
      q = moved(after)
      cross = before[:way][0] * after[:way][1] - before[:way][1] * after[:way][0]
      if cross.abs < 1e-4
        ends = [[before[:b], before], [after[:a], after]].map { |at, e| [at[0] - e[:way][1] * e[:far], at[1] + e[:way][0] * e[:far]] }
        return (before[:far] - after[:far]).abs < 1e-9 ? [ends[1]] : ends
      end
      t = ((q[0] - p[0]) * after[:way][1] - (q[1] - p[1]) * after[:way][0]) / cross
      [[p[0] + before[:way][0] * t, p[1] + before[:way][1] * t]]
    end

    # A point of a side after it moved in, to its left.
    def moved(edge)
      [edge[:a][0] - edge[:way][1] * edge[:far], edge[:a][1] + edge[:way][0] * edge[:far]]
    end

    # Whether the outline does not cross itself, and keeps its distance everywhere.
    def right?(ring, pieces, far)
      sides = ring.each_index.map { |i| [ring[i], ring[(i + 1) % ring.size]] }
      return false if sides.each_index.any? { |i| sides.each_index.any? { |j| j > i + 1 && !(i.zero? && j == sides.size - 1) && cross?(*sides[i], *sides[j]) } }
      ground = pieces.map(&:first)
      ring.all? { |p| (Tin.inside?(p, ground) || pieces.any? { |a, b, _| TopoEdit.to_segment(p[0], p[1], a, b) < NEAR }) && pieces.all? { |a, b, i| TopoEdit.to_segment(p[0], p[1], a, b) > far[i].to_f - NEAR } }
    end

    # Whether two pieces of line really cross: not when they only touch.
    def cross?(a, b, c, d)
      side = ->(p, q, r) { (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]) }
      s = [side.call(a, b, c), side.call(a, b, d), side.call(c, d, a), side.call(c, d, b)]
      s.all? { |v| v.abs > 1e-7 } && (s[0] > 0) != (s[1] > 0) && (s[2] > 0) != (s[3] > 0)
    end

    # --- a strip along a line

    # The two sides of a strip, long enough to pass any lot around: [[a, b], [c, d]].
    def edges_of_strip(from, to, wide, reach)
      raise ArgumentError, 'Click two different points for the middle of the strip' if SurveyMath.distance(from, to) < 0.01
      way = unit(from, to)
      [1, -1].map do |k|
        off = [-way[1] * wide / 2.0 * k, way[0] * wide / 2.0 * k]
        [[from[0] + off[0] - way[0] * reach, from[1] + off[1] - way[1] * reach], [to[0] + off[0] + way[0] * reach, to[1] + off[1] + way[1] * reach]]
      end
    end

    # The part of a lot within a strip: { lines: [[a, b], ...], area: }
    def strip(plot, from, to, wide)
      ring = Plots.pieces(plot).map(&:first)
      reach = ring.map { |p| SurveyMath.distance(p, from) }.max + 1.0
      edges = edges_of_strip(from, to, wide, reach)
      cut = clip(clip(ring, *edges[0].reverse), *edges[1])
      outline = SurveyMath.signed_area(plot['points'], plot['bulges']) < 0 ? Slices.counterclockwise(plot['points'], plot['bulges']) : [plot['points'], plot['bulges']]
      lines = edges.flat_map { |a, b| Slices.stretches(outline, a, b).map { |h, k| [h[:at], k[:at]] } }
      { lines: lines, ring: cut, area: cut.size < 3 ? 0.0 : SurveyMath.signed_area(cut, [0.0] * cut.size).abs }
    end

    # What is left of the line from a to b.
    def clip(ring, a, b)
      left = ->(p) { (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]) }
      ring.each_index.flat_map do |i|
        p = ring[i - 1]
        q = ring[i]
        u = left.call(p)
        v = left.call(q)
        out = []
        out << [p[0] + (q[0] - p[0]) * u / (u - v), p[1] + (q[1] - p[1]) * u / (u - v)] if (u > 0) != (v > 0)
        out << q if v > 0
        out
      end
    end
  end

  # Setback lines and easements in the drawing. Each is a group that knows its lot, and
  # is drawn again when the lot changes.
  module Zones
    KINDS = %w[setback easement].freeze
    TAGS = { 'setback' => ['Survey - Setback', [230, 119, 0]], 'easement' => ['Survey - Easement', [112, 72, 232]] }.freeze

    module_function

    def zone?(entity)
      entity.is_a?(Sketchup::Group) && KINDS.include?(entity.get_attribute(Builder::DICT, 'kind'))
    end

    def all
      Sketchup.active_model.entities.grep(Sketchup::Group).select { |g| zone?(g) } # rubocop:disable SketchupSuggestions/ModelEntities
    end

    # facts: { 'kind', 'of' => number of the lot, and
    #   'front' => [side, corners, middle of it], 'far' => [front, side, rear]   for setbacks
    #   'from', 'to', 'wide', 'name'                                            for easements }
    def shape(facts, plot)
      if facts['kind'] == 'easement'
        found = Setbacks.strip(plot, facts['from'], facts['to'], facts['wide'])
        return found.merge(words: [facts['name'], LotTable.area(found[:area], LotTable.look_of(plot['pid']))])
      end
      pieces = Plots.pieces(plot)
      kinds = Setbacks.kinds(pieces, front_of(facts, plot))
      ring = Setbacks.inset(pieces, kinds.map { |i, k| [i, facts['far'][%w[front side rear].index(k)]] }.to_h)
      area = SurveyMath.signed_area(ring, [0.0] * ring.size)
      { lines: ring.each_index.map { |i| [ring[i], ring[(i + 1) % ring.size]] }, ring: ring, area: area, words: ['BUILDABLE AREA', LotTable.area(area, LotTable.look_of(plot['pid']))] }
    end

    # The road side keeps its number, unless corners came or went: then it is the side
    # closest to where it was.
    def front_of(facts, plot)
      side, corners, middle = facts['front']
      return side if corners == plot['points'].size
      Plots.pieces(plot).min_by { |a, b, _| TopoEdit.to_segment(middle[0], middle[1], a, b) }[2]
    end

    def draw(group, facts, plot)
      found = shape(facts, plot)
      raise ArgumentError, 'The strip does not cross this lot' if found[:lines].empty?
      group.entities.clear!
      name, rgb = TAGS[facts['kind']]
      layer = Builder.tag(name, rgb)
      Looks.set_type(layer, 'Dash') if Looks.types.include?('Dash')
      paint = Builder.material(name, rgb)
      z = height(plot['pid'])
      found[:lines].each do |a, b|
        edge = group.entities.add_line(*[a, b].map { |p| at(p, z) })
        next unless edge
        edge.material = paint
        edge.layer = layer
      end
      label(group.entities, found, facts, z, plot)
      group.layer = layer
      group.name = facts['kind'] == 'setback' ? "Setback of #{plot['name']}" : "#{facts['name']} on #{plot['name']}"
      { 'kind' => facts['kind'], 'facts' => JSON.generate(facts), 'made' => key(plot) }.each { |k, v| group.set_attribute(Builder::DICT, k, v) }
      found
    end

    def at(p, z)
      q = Builder.to_model(p[0], p[1])
      Geom::Point3d.new(q.x, q.y, z)
    end

    # A little above the lot in the model, so that both can be seen.
    def height(pid)
      line = Plots.find(pid)
      corner = JSON.parse(line.get_attribute(Builder::DICT, 'boundary'))['points'][0]
      Geom::Point3d.new(*corner).transform(Builder.world_of(line)).z.to_f + 0.01 * Builder::M
    end

    def label(ents, found, facts, z, plot)
      ring = found[:ring]
      return if ring.size < 3
      look = LotTable.look_of(plot['pid'])
      size = LotTable.size(look, plot)
      high = size
      longest = found[:words].map(&:size).max * Builder::WIDE_CAPITALS
      middle, room = Builder.roomiest(ring, [0.0] * ring.size, longest / 3.2)
      high = [high, room / longest * 0.9].min
      return if high < 0.01
      turn = 0.0
      if facts['kind'] == 'easement' # along the strip
        way = SurveyMath.azimuth(facts['from'], facts['to'])
        turn = 90.0 - way
        turn -= 180.0 while turn > 90.0
        turn += 180.0 while turn <= -90.0
        a, b = found[:lines].max_by { |p, q| SurveyMath.distance(p, q) }
        middle = Builder.centroid(ring)
        high = [size, facts['wide'] / 3.6, SurveyMath.distance(a, b) / longest * 0.9].min
      else
        # Along the road side, clear of the name of the lot, which stands in the middle.
        spot = beside_road(ring, facts, longest, size)
        middle, high, turn = spot if spot
      end
      r = turn * Math::PI / 180.0
      down = facts['kind'] == 'setback' && !spot ? -high * 3.2 : 0.0
      found[:words].each_with_index do |words, i|
        off = (i.zero? ? 0.75 : -0.75) * high + down
        p = [middle[0] - Math.sin(r) * off, middle[1] + Math.cos(r) * off]
        Builder.add_label(ents, words, at(p, z), high, turn, look.merge('text_style' => 'flat', 'text_color' => format('#%02x%02x%02x', *TAGS[facts['kind']][1]), 'text_tag' => TAGS[facts['kind']][0]))
      end
    end

    # Where two lines of text fit along a side of the outline, the road side first:
    # [middle, height of the letters, turn], or nil in an odd shape.
    def beside_road(ring, facts, longest, size)
      road = facts['front'][2]
      sides = ring.each_index.map { |i| [ring[i], ring[(i + 1) % ring.size]] }.select { |a, b| SurveyMath.distance(a, b) > 0.1 }
      near = sides.min_by { |a, b| SurveyMath.distance([(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0], road) }
      ([near] + sides.sort_by { |a, b| -SurveyMath.distance(a, b) }).compact.uniq.each do |a, b|
        spot = along(ring, a, b, longest, size, facts['far'][0])
        return spot if spot
      end
      nil
    end

    def along(ring, a, b, longest, size, set_in)
      way = Setbacks.unit(a, b)
      deep = ring.map { |p| (p[1] - a[1]) * way[0] - (p[0] - a[0]) * way[1] }.max
      high = [size, SurveyMath.distance(a, b) / longest * 0.85, deep / 9.0].min
      return if high < 0.01
      # The bearings of the lot stand along its side, so a small setback needs more room.
      off = high * 1.25 + [high * 0.7, [size * 2.5 - set_in, deep / 6.0].min].max
      at = ->(u, v) { [(a[0] + b[0]) / 2.0 + way[0] * u - way[1] * v, (a[1] + b[1]) / 2.0 + way[1] * u + way[0] * v] }
      half = longest * high / 2.0
      return unless [-half, half].product([off - high * 1.3, off + high * 1.3]).all? { |u, v| Tin.inside?(at.call(u, v), ring) }
      turn = 90.0 - SurveyMath.azimuth(a, b)
      turn -= 180.0 while turn > 90.001
      turn += 180.0 while turn <= -89.999
      [at.call(0.0, off), high, turn]
    end

    # Changes with the lot, its place, the units and the style of its letters.
    def key(plot)
      look = LotTable.look_of(plot['pid'])
      JSON.generate([plot['points'].map { |p| p.map { |v| v.round(5) } }, plot['bulges'].map { |v| v.round(8) }, plot['name'], height(plot['pid']).round(3), Units.unit, LotTable.size(look, plot).round(4), look.values_at('font', 'bold', 'area_as')])
    end

    # What has to be done for a zone after a change, or nil. It goes with its lot.
    def job_for(group)
      facts = JSON.parse(group.get_attribute(Builder::DICT, 'facts'))
      lot = Plots.find(facts['of'])
      return -> { group.erase! } if lot.nil?
      plot = Plots.of(lot)
      old = !lot.hidden? && group.get_attribute(Builder::DICT, 'made') != key(plot)
      return if !old && group.hidden? == lot.hidden?
      lambda do
        group.hidden = lot.hidden?
        next unless old
        group.transformation = Geom::Transformation.new
        begin
          draw(group.make_unique, facts, plot)
        rescue ArgumentError # it does not fit in the lot any more: kept, to come back when it does
          group.entities.clear!
          group.entities.add_cpoint(at(plot['points'][0], height(plot['pid'])))
          group.set_attribute(Builder::DICT, 'made', key(plot))
        end
      end
    end

    # Makes a zone, or changes the one of its kind that the lot has.
    def make(facts, plot)
      old = facts['kind'] == 'setback' && all.find { |g| g.get_attribute(Builder::DICT, 'kind') == 'setback' && JSON.parse(g.get_attribute(Builder::DICT, 'facts'))['of'] == facts['of'] }
      group = old || Sketchup.active_model.entities.add_group # rubocop:disable SketchupSuggestions/ModelEntities
      group.transformation = Geom::Transformation.new if old
      draw(group, facts, plot)
    end
  end

  module Actions
    module_function

    # Distances of the road side, the sides and the rear, as typed.
    def setback_sizes(p)
      sizes = %w[front side rear].map do |k|
        size = p[k].to_s.strip.empty? ? 0.0 : Units.read(p[k])
        raise ArgumentError, "The #{k} setback is not a size: #{p[k]}" unless size && size >= 0
        size
      end
      raise ArgumentError, 'Type how far the building has to stay from the road, the sides or the rear' if sizes.all?(&:zero?)
      sizes
    end

    def start_setbacks(p)
      sizes = setback_sizes(p)
      Builder.step_out
      Tools.choose(Tools::PickRoadSide.new(Plots.picked, sizes))
      { 'quiet' => true }
    end

    # plots: the lots. line: [from, to] of the side that was clicked; every lot takes its
    # own side closest to that line.
    def make_setbacks(plots, sizes, line)
      failed = []
      made = Builder.operation('Setback Lines') do
        done = plots.map do |plot|
          front = nearest_side(plot, line)
          a, b = plot['points'].values_at(front, (front + 1) % plot['points'].size)
          facts = { 'kind' => 'setback', 'of' => plot['pid'], 'front' => [front, plot['points'].size, [(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0]], 'far' => sizes }
          begin
            Zones.shape(facts, plot)
            Zones.make(facts, plot)
          rescue ArgumentError => e
            failed << "#{plot['name']}: #{e.message}"
            nil
          end
        end.compact
        raise ArgumentError, failed.first(3).join("\n") if done.empty?
        done
      end
      told = made.size == 1 ? "Setback lines drawn. You can build on #{Units.area(made[0][:area])}." : "Setback lines drawn for #{made.size} lots."
      { 'message' => ["#{told} They follow when the lot changes.", *failed.first(3)].join("\n"), 'warn' => !failed.empty? }
    end

    # The side that runs along a line and is closest to it.
    def nearest_side(plot, line)
      way = SurveyMath.azimuth(*line)
      points = plot['points']
      points.each_index.min_by do |i|
        a, b = points.values_at(i, (i + 1) % points.size)
        middle = [(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0]
        turn = (SurveyMath.azimuth(a, b) - way) % 180.0
        turn = [turn, 180.0 - turn].min
        long = SurveyMath.distance(a, b)
        u = Setbacks.unit(*line)
        off = ((middle[0] - line[0][0]) * -u[1] + (middle[1] - line[0][1]) * u[0]).abs
        off + turn * 0.5 + (long < 0.05 ? 1e6 : 0.0)
      end
    end

    # kind: 'road' takes the land out of the lots; 'easement' only marks it.
    def start_strip(p)
      wide = Units.read(p['width'])
      raise ArgumentError, 'Type how wide it is' unless wide && wide > 0
      road = p['kind'] != 'easement'
      Builder.step_out
      if road
        work = slicing
        Tools.choose(Tools::DrawStrip.new(wide, work))
      else
        name = p['name'].to_s.strip
        Tools.choose(Tools::DrawStrip.new(wide, nil, Plots.picked, name.empty? ? 'EASEMENT' : name.upcase))
      end
      { 'quiet' => true }
    end

    # from and to: survey metres
    def make_easement(plots, from, to, wide, name)
      made = Builder.operation('Easement') do
        done = plots.map do |plot|
          next if Setbacks.strip(plot, from, to, wide)[:lines].empty?
          Zones.make({ 'kind' => 'easement', 'of' => plot['pid'], 'from' => from, 'to' => to, 'wide' => wide, 'name' => name }, plot)
        end.compact
        raise ArgumentError, 'That line does not cross a lot. Click its two ends so that it runs over the lots.' if done.empty?
        done
      end
      sum = made.inject(0.0) { |all, z| all + z[:area] }
      { 'message' => "Easement drawn on #{made.size} #{made.size == 1 ? 'lot' : 'lots'}: #{Units.area(sum)}. The lots keep this land." }
    end

    # from and to: in the plan of the subdivision
    def road_plan(plan, from, to, wide)
      before = Slices.numbers(plan)
      reach = plan['points'].map { |p| SurveyMath.distance(p, from) }.max + 1.0
      cuts = Setbacks.edges_of_strip(from, to, wide, reach)
      crossed = false
      cuts.each do |a, b|
        begin
          plan = Slices.add(plan, a, b, true)
          crossed = true
        rescue ArgumentError # this side of the road runs outside the land
          next
        end
      end
      raise ArgumentError, 'That line does not cross the land. Click its two ends so that it runs over it.' unless crossed
      way = Setbacks.unit(from, to)
      lots = Slices.evaluate(plan)[0]
      road = lots.select do |_, lot|
        ring = SurveyMath.outline(lot['points'], lot['bulges'], true)
        ring.all? { |p| ((p[0] - from[0]) * -way[1] + (p[1] - from[1]) * way[0]).abs < wide / 2.0 + 0.001 }
      end.keys
      raise ArgumentError, 'The road is as wide as the land. Type a smaller width.' if road.size == lots.size
      road.each { |id| plan = Slices.leave_out(plan, id) }
      [plan, road.inject(0.0) { |s, id| s + lots[id]['area'] }, before]
    end

    def make_road(work, from, to, wide)
      plan, area, before = road_plan(work['plan'], from, to, wide)
      names = (Slices.numbers(plan) - (work['sub'] ? before : [])).map { |id| [id, "Lot #{id}"] }.to_h
      save_plan(work, plan, 'Road', names)
      { 'message' => "Road cut out: #{Units.area(area)}, #{Units.length(wide)} wide. #{Slices.numbers(plan).size} lots are left, with their new areas." }
    end
  end
end
