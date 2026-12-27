# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Taking one lot out of a subdivision: a neighbour gets it, two neighbours share it,
  # or it belongs to no lot. Pure geometry in metres; see Slices for the plan.
  #
  # When leaving out a line does it, that is how it is done. Otherwise the plan gets a
  # step between its lines: { 'give' => lot, 'to' => lot } or { 'out' => lot }. Lines
  # that come later cut what is there then, so all other changes go on working.
  module Slices
    NEAR = 1e-5  # metres that count as the same place
    TIDY = 60    # with more lines, trying which one to leave out takes too long

    module_function

    def line?(step)
      step.key?('a')
    end

    # Steps change the lots while they are worked out.
    def take_step(lots, step, corners)
      if step.key?('out')
        land = lots.delete(step['out'])
        raise ArgumentError, 'That leaves nothing of the land that belongs to no lot' if land.nil? || SurveyMath.signed_area(*land) < SMALL
      else
        one = lots[step['to']]
        two = lots.delete(step['give'])
        return if two.nil? && one.nil?
        raise ArgumentError, 'Lots that were joined would come apart' unless one && two
        lots[step['to']] = united(one, two, corners) || raise(ArgumentError, 'Lots that were joined would come apart')
      end
    end

    # One lot that has it all: then nothing is divided any more.
    def whole?(plan)
      numbers(plan).size == 1 && outs(plan).empty?
    end

    # The numbers of lots that were left out, for a road or a park.
    def outs(plan)
      plan['slices'].map { |s| s['out'] }.compact
    end

    # The land of a lot that was left out, or nil.
    def left_out(plan, id)
      evaluate(plan.merge('slices' => plan['slices'].reject { |s| s['out'] == id }))[0][id]
    rescue ArgumentError
      nil
    end

    # --- two lots into one

    def sides_of(lot)
      points, bulges = lot
      points.each_index.map { |i| [points[i], points[(i + 1) % points.size], bulges[i] || 0.0] }
    end

    def same?(p, q)
      (p[0] - q[0]).abs < NEAR && (p[1] - q[1]).abs < NEAR
    end

    # Straight sides cut where corners of the other lot lie on them.
    def cut_at(sides, corners)
      sides.flat_map do |a, b, bulge|
        next [[a, b, bulge]] if bulge.abs > 1e-9
        long = SurveyMath.distance(a, b)
        next [] if long < NEAR
        way = [(b[0] - a[0]) / long, (b[1] - a[1]) / long]
        on = corners.map do |c|
          x = c[0] - a[0]
          y = c[1] - a[1]
          t = x * way[0] + y * way[1]
          [t, c] if t > NEAR && t < long - NEAR && (x * way[1] - y * way[0]).abs < NEAR
        end
        stops = [a] + on.compact.sort_by(&:first).map(&:last).each_with_object([]) { |c, all| all << c unless all.any? && same?(all.last, c) } + [b]
        stops.each_cons(2).map { |p, q| [p, q, 0.0] }
      end
    end

    # Where two lots lie against each other: [[a, b], ...], along the first one.
    def border(one, two)
      mine = cut_at(sides_of(one), two[0])
      others = cut_at(sides_of(two), one[0])
      mine.select { |a, b, k| k.abs < 1e-9 && others.any? { |c, d, j| j.abs < 1e-9 && same?(a, d) && same?(b, c) } }.map { |a, b, _| [a, b] }
    end

    def length_of(pieces)
      pieces.inject(0.0) { |sum, (a, b)| sum + SurveyMath.distance(a, b) }
    end

    # The outline of two lots together, or nil if they do not lie against each other
    # or close in something between them. corners: those of the parcel, which stay.
    def united(one, two, corners)
      mine = cut_at(sides_of(one), two[0])
      others = cut_at(sides_of(two), one[0])
      gone = []
      mine = mine.reject do |a, b, k|
        at = k.abs < 1e-9 && others.index { |c, d, j| j.abs < 1e-9 && same?(a, d) && same?(b, c) }
        at && gone << others.delete_at(at)
      end
      return nil if length_of(gone.map { |a, b, _| [a, b] }) < SMALL
      left = mine + others
      ring = [left.shift]
      until left.empty?
        nexts = left.each_index.select { |i| same?(left[i][0], ring.last[1]) }
        return nil unless nexts.size == 1
        ring << left.delete_at(nexts[0])
      end
      return nil unless same?(ring.last[1], ring[0][0])
      tidy(ring, corners)
    end

    # Takes out corners that only came from a line that is not there any more.
    def tidy(ring, corners)
      at = 0
      while at < ring.size && ring.size > 2
        here = ring[at - 1]
        after = ring[at]
        whole = corners.any? { |c| same?(c, after[0]) } ? nil : run_on(here, after)
        if whole
          ring[at - 1] = whole
          ring.delete_at(at)
          at = 0
        else
          at += 1
        end
      end
      [ring.map(&:first), ring.map(&:last)]
    end

    # Two sides as one, if the second goes on straight or along the same curve.
    def run_on(one, two)
      a, b, k = one
      _, c, j = two
      if k.abs < 1e-9 && j.abs < 1e-9
        long = SurveyMath.distance(a, c)
        return nil if long < NEAR
        off = ((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])).abs / long
        ahead = (b[0] - a[0]) * (c[0] - b[0]) + (b[1] - a[1]) * (c[1] - b[1]) > 0
        return off < NEAR && ahead ? [a, c, 0.0] : nil
      end
      return nil if k.abs < 1e-9 || j.abs < 1e-9 || k * j < 0
      return nil unless SurveyMath.distance(Subdivide.center_of(a, b, k), Subdivide.center_of(b, c, j)) < 1e-4
      turn = Math.atan(k) + Math.atan(j)
      turn.abs < Math::PI / 2.0 - 0.01 ? [a, c, Math.tan(turn)] : nil
    end

    # --- who can get a lot

    def shape_of(lot)
      [lot['points'], lot['bulges']]
    end

    # [[number, metres they share], ...], the longest border first.
    def neighbours(lots, id)
      mine = shape_of(lots[id])
      list = lots.reject { |n, _| n == id }.map { |n, l| [n, length_of(border(mine, shape_of(l)))] }
      list.select { |_, long| long > SMALL }.sort_by { |n, long| [-long, n] }
    end

    # What can be done with a lot: [{ 'key', 'to', 'plan', 'changes' => { number => [before, after] } }].
    # 'key' is the number of a neighbour, 'share' or 'out'.
    def choices(plan, id)
      lots, = evaluate(plan)
      raise ArgumentError, 'That lot is no longer there' unless lots[id]
      raise ArgumentError, 'This is the only lot. Use Remove Subdivision instead.' if lots.size < 2
      near = neighbours(lots, id)
      list = near.map { |n, _| choice(lots, n.to_s, [n]) { give(plan, id, n) } }
      list << shared(plan, lots, id, near)
      list << choice(lots, 'out', []) { leave_out(plan, id) }
      list.compact
    end

    # nil if it cannot be done.
    def choice(lots, key, to)
      made = yield
      now = evaluate(made)[0]
      { 'key' => key, 'to' => to, 'plan' => made, 'changes' => to.map { |n| [n, [lots[n]['area'], now[n]['area']]] }.to_h }
    rescue ArgumentError
      nil
    end

    # Between two neighbours on either side; those with the longest borders first.
    def shared(plan, lots, id, near)
      near.first(4).map(&:first).combination(2).each do |a, b|
        found = choice(lots, 'share', [a, b]) { share(plan, id, a, b) }
        return found if found
      end
      nil
    end

    # --- doing it

    def leave_out(plan, id)
      done = plan.merge('slices' => plan['slices'] + [{ 'out' => id }])
      raise ArgumentError, 'This is the only lot' if evaluate(done)[0].empty?
      checked(done.merge('rest' => rest_of(done)))
    end

    # A lot that was left out is a lot again.
    def put_back(plan, id)
      raise ArgumentError, 'That lot was not left out' unless outs(plan).include?(id)
      checked(plan.merge('slices' => plan['slices'].reject { |s| s['out'] == id }))
    end

    def give(plan, id, to)
      lots, = evaluate(plan)
      raise ArgumentError, 'That lot is no longer there' unless lots[id] && lots[to]
      without_line(plan, lots, id, to) || begin
        done = checked(plan.merge('slices' => plan['slices'] + [{ 'give' => id, 'to' => to }]))
        done.merge('rest' => rest_of(done))
      end
    end

    # The same by leaving out the line between them, if no other lot changes by that.
    def without_line(plan, lots, id, to)
      return nil if plan['slices'].size > TIDY || plan['slices'].any? { |s| !line?(s) }
      middle = border(shape_of(lots[id]), shape_of(lots[to])).max_by { |a, b| SurveyMath.distance(a, b) }
      return nil unless middle
      middle = [0, 1].map { |k| (middle[0][k] + middle[1][k]) / 2.0 }
      plan['slices'].each_index do |i|
        s = plan['slices'][i]
        next if TopoEdit.to_segment(middle[0], middle[1], s['a'], s['b']) > NEAR * 10
        begin
          made = remove_line(plan, i)
          now = evaluate(made)[0]
        rescue ArgumentError
          next
        end
        whole = lot_at(now, middle)
        next unless whole && (now[whole]['area'] - lots[id]['area'] - lots[to]['area']).abs < 1e-5
        rest = lots.reject { |n, _| [id, to].include?(n) }
        names = rest.map { |n, l| [same_lot(now, l), n] }.to_h.merge(whole => to)
        next if names.key?(nil) || names.size != now.size
        return renamed(made, names, plan)
      end
      nil
    end

    # Which lot lies where this one was.
    def same_lot(lots, lot)
      found = lots.find { |_, l| l['points'].size == lot['points'].size && (l['area'] - lot['area']).abs < 1e-6 && lot['points'].all? { |p| l['points'].any? { |q| same?(p, q) } } }
      found && found[0]
    end

    # Lots keep their numbers, whatever line cuts them now.
    def renamed(plan, names, before)
      to = ->(n) { names[n] || n }
      steps = plan['slices'].map { |s| s.merge('of' => to.call(s['of']), 'new' => to.call(s['new'])) }
      made = plan.merge('root' => to.call(plan['root']), 'slices' => steps)
      made.merge('rest' => Array(before['rest']) & numbers(made))
    end

    # Each neighbour gets half of the area. The new line lies between the two borders
    # and halves the angle between them.
    def share(plan, id, a, b)
      lots, = evaluate(plan)
      mine = shape_of(lots[id])
      borders = [a, b].map { |n| border(mine, shape_of(lots[n])) }
      raise ArgumentError, 'Only neighbours can share a lot' if borders.any?(&:empty?)
      half = lots[id]['area'] / 2.0
      ways = borders.map { |list| way_of(list) }
      ways[1] = ways[1].map(&:-@) if ways[0][0] * ways[1][0] + ways[0][1] * ways[1][1] < 0
      sum = [ways[0][0] + ways[1][0], ways[0][1] + ways[1][1]]
      turned = [ways[0][0] - ways[1][0], ways[0][1] - ways[1][1]]
      [sum, turned].each do |way|
        long = Math.hypot(*way)
        next if long < 1e-3
        made = halved(plan, lots[id], id, [way[0] / long, way[1] / long], half)
        next unless made
        other = numbers(made).max
        now = evaluate(made)[0]
        [[id, other], [other, id]].each do |for_a, for_b|
          next unless [[for_a, 0, a], [for_b, 1, b]].all? do |part, k, n|
            length_of(border(shape_of(now[part]), shape_of(lots[n]))) > length_of(borders[k]) * 0.999
          end
          return give(give(made, for_a, a), for_b, b)
        end
      end
      raise ArgumentError, 'This lot does not lie between those two'
    end

    # The direction of the longest piece of a border.
    def way_of(pieces)
      a, b = pieces.max_by { |p, q| SurveyMath.distance(p, q) }
      long = SurveyMath.distance(a, b)
      [(b[0] - a[0]) / long, (b[1] - a[1]) / long]
    end

    # The lot cut in two equal parts in a direction, or nil.
    def halved(plan, lot, id, way, half)
      ring = SurveyMath.outline(lot['points'], lot['bulges'], true)
      along = ring.map { |p| p[0] * way[0] + p[1] * way[1] }.minmax
      across = ring.map { |p| p[1] * way[0] - p[0] * way[1] }
      middle = across.minmax.inject(:+) / 2.0
      ends = along.map { |t| [way[0] * t - way[1] * middle, way[1] * t + way[0] * middle] }
      number = highest(plan) + 1
      cut = { 'a' => ends[0], 'b' => ends[1], 'of' => id, 'new' => number }
      small = { 'points' => lot['points'], 'bulges' => lot['bulges'], 'root' => id, 'slices' => [cut] }
      line = part_off(small, 0, number, half)['slices'][0]
      checked(plan.merge('slices' => plan['slices'] + [line]))
    rescue ArgumentError
      nil
    end

    # --- lines that still part something

    # { index of the line => [[a, b], ...] }: the pieces with different lots on either
    # side. Lines inside lots that were joined do not show.
    def visible(plan, lots = nil)
      lines = plan['slices'].each_index.select { |i| line?(plan['slices'][i]) }
      whole = lines.map { |i| [i, [plan['slices'][i].values_at('a', 'b')]] }.to_h
      return whole if lines.size == plan['slices'].size
      lots ||= evaluate(plan)[0]
      rings = lots.map { |id, l| [id, l['points'], SurveyMath.outline(l['points'], l['bulges'], true)] }
      whole.map { |i, list| [i, parting(list[0], rings)] }.reject { |_, list| list.empty? }.to_h
    end

    def parting(line, rings)
      corners = rings.flat_map { |_, points, _| points }
      pieces = cut_at([[line[0], line[1], 0.0]], corners)
      pieces = pieces.select do |a, b, _|
        long = SurveyMath.distance(a, b)
        off = [-(b[1] - a[1]) / long, (b[0] - a[0]) / long].map { |v| v * [long / 100.0, 0.002].min }
        middle = [(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0]
        sides = [1, -1].map do |way|
          p = [middle[0] + off[0] * way, middle[1] + off[1] * way]
          found = rings.find { |_, _, ring| Tin.inside?(p, ring) }
          found && found[0]
        end
        sides[0] != sides[1]
      end
      pieces.map { |a, b, _| [a, b] }.each_with_object([]) do |piece, all|
        all.any? && same?(all.last[1], piece[0]) ? all.last[1] = piece[1] : all << piece.dup
      end
    end
  end
end
