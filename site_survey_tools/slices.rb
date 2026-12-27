# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Divides a parcel with straight slices, one after the other, in any direction.
  # Pure geometry in metres.
  #
  # A plan is { 'points', 'bulges', 'root', 'slices' }. The parcel starts as one lot
  # with the number root. Each slice is { 'a', 'b', 'of', 'new' }: the line from a
  # to b cuts lot number 'of'; what is on its right becomes lot 'new'. 'rest' has
  # the numbers of the lots that share the remainder (version 3.2: one number or nil).
  module Slices
    SMALL = 0.01 # shortest slice (m) and smallest lot (sq.m)

    module_function

    # Works out all lots: [{ number => { 'points', 'bulges', 'area' } }, slices]. The
    # slices come back with their ends on the outline of the lot they cut.
    def evaluate(plan)
      points, bulges = counterclockwise(plan['points'], plan['bulges'])
      lots = { plan['root'] => [points, bulges] }
      slices = plan['slices'].map do |s|
        next s.tap { take_step(lots, s, plan['points']) } unless line?(s)
        lot = lots[s['of']] || raise(ArgumentError, 'One of the lines no longer has a lot to cut')
        chord = chord_for(lot, s['a'], s['b']) || raise(ArgumentError, 'That would push another line out of its lot')
        lots[s['of']], lots[s['new']] = divide(lot, chord)
        s.merge('a' => chord[0][:at], 'b' => chord[1][:at])
      end
      out = lots.map { |id, (q, b)| [id, { 'points' => q, 'bulges' => b, 'area' => SurveyMath.signed_area(q, b) }] }.to_h
      raise ArgumentError, 'That leaves nothing for one of the lots' if out.values.any? { |l| l['area'] < SMALL }
      [out, slices]
    end

    def counterclockwise(points, bulges)
      return [points, bulges] if SurveyMath.signed_area(points, bulges) >= 0
      [points.reverse, bulges.reverse.rotate(1).map { |b| -b }]
    end

    # --- cutting one lot -----------------------------------------------------------

    # Where a line meets the outline: [{ :t along it, :side, :u along that side, :at }].
    def hits(lot, o, dir)
      points, bulges = lot
      found = points.each_index.flat_map do |i|
        a = points[i]
        b = points[(i + 1) % points.size]
        bulge = bulges[i] || 0.0
        (bulge.abs < 1e-9 ? on_line(a, b, o, dir) : on_arc(a, b, bulge, o, dir)).map do |t, u|
          side = i
          if u > 1 - 1e-9 # the end of a side is the start of the next
            side = (i + 1) % points.size
            u = 0.0
          end
          at = u < 1e-9 ? points[side] : [o[0] + dir[0] * t, o[1] + dir[1] * t]
          { t: t, side: side, u: u < 1e-9 ? 0.0 : u, at: at }
        end
      end
      found.sort_by { |h| h[:t] }.each_with_object([]) { |h, list| list << h if list.empty? || h[:t] - list.last[:t] > 1e-7 }
    end

    def on_line(a, b, o, dir)
      ex = b[0] - a[0]
      ey = b[1] - a[1]
      cross = dir[0] * ey - dir[1] * ex
      return [] if cross.abs < 1e-12 * Math.hypot(ex, ey) || cross.zero?
      u = (dir[1] * (a[0] - o[0]) - dir[0] * (a[1] - o[1])) / cross
      length = Math.hypot(ex, ey)
      slack = 1e-9 / [length, 1e-9].max
      return [] if u < -slack || u > 1 + slack
      [[((a[0] - o[0]) * ey - (a[1] - o[1]) * ex) / cross, [[u, 0.0].max, 1.0].min]]
    end

    def on_arc(a, b, bulge, o, dir)
      c = Subdivide.center_of(a, b, bulge)
      r = SurveyMath.distance(c, a)
      along = (c[0] - o[0]) * dir[0] + (c[1] - o[1]) * dir[1]
      off2 = (c[0] - o[0])**2 + (c[1] - o[1])**2 - along * along
      return [] if off2 >= r * r
      half = Math.sqrt(r * r - off2)
      from = Math.atan2(a[1] - c[1], a[0] - c[0])
      sweep = SurveyMath.sweep(bulge)
      [along - half, along + half].map do |t|
        p = [o[0] + dir[0] * t, o[1] + dir[1] * t]
        turn = Math.atan2(p[1] - c[1], p[0] - c[0]) - from
        turn = sweep > 0 ? turn % (2 * Math::PI) : -(-turn % (2 * Math::PI))
        u = turn / sweep
        u = 0.0 if u > 1 && (2 * Math::PI / sweep.abs - u).abs < 1e-9 # just before the start
        u <= 1 + 1e-9 ? [t, [u, 1.0].min] : nil
      end.compact
    end

    # The stretches of the line through a and b that lie inside a lot, as pairs of
    # hits; t is measured from a.
    def stretches(lot, a, b)
      length = SurveyMath.distance(a, b)
      return [] if length < 1e-9
      dir = [(b[0] - a[0]) / length, (b[1] - a[1]) / length]
      ring = SurveyMath.outline(lot[0], lot[1], true, nil)
      list = hits(lot, a, dir)
      parts = []
      list.each_cons(2) do |h, k|
        middle = (h[:t] + k[:t]) / 2.0
        next unless Tin.inside?([a[0] + dir[0] * middle, a[1] + dir[1] * middle], ring)
        # Only touching a corner does not end a stretch.
        if parts.last && parts.last[1].equal?(h)
          parts.last[1] = k
        else
          parts << [h, k]
        end
      end
      parts.select { |h, k| k[:t] - h[:t] > SMALL }
    end

    # The stretch a slice covers in its lot: around its middle, or else the longest.
    def chord_for(lot, a, b)
      list = stretches(lot, a, b)
      middle = SurveyMath.distance(a, b) / 2.0
      list.find { |h, k| middle.between?(h[:t], k[:t]) } || list.max_by { |h, k| k[:t] - h[:t] }
    end

    # The two parts of a lot: left and right of the chord.
    def divide(lot, chord)
      [part(lot, chord[1], chord[0]), part(lot, chord[0], chord[1])]
    end

    # The outline from one hit on to another, closed by the chord.
    def part(lot, from, to)
      points, bulges = lot
      n = points.size
      out = []
      turns = []
      side = from[:side]
      u = from[:u]
      at = from[:at]
      first = true
      loop do
        last = side == to[:side] && (!first || to[:u] > u)
        upto = last ? to[:u] : 1.0
        if upto - u > 1e-9
          out << at
          turns << piece_of(bulges[side] || 0.0, upto - u)
        end
        break if last
        side = (side + 1) % n
        at = points[side]
        u = 0.0
        first = false
      end
      [out + [to[:at]], turns + [0.0]]
    end

    def piece_of(bulge, share)
      bulge.abs < 1e-9 ? 0.0 : Math.tan(Math.atan(bulge) * share)
    end

    # --- changing a plan -------------------------------------------------------------

    # Of the lots that are there.
    def numbers(plan)
      plan['slices'].inject([plan['root']]) { |list, s| line?(s) ? list + [s['new']] : list - [s['out'] || s['give']] }
    end

    # Numbers are not used twice.
    def highest(plan)
      ([plan['root']] + plan['slices'].map { |s| s['new'] }.compact).max
    end

    # The number of the lot at a place, or nil.
    def lot_at(lots, p)
      found = lots.find { |_, l| Tin.inside?(p, SurveyMath.outline(l['points'], l['bulges'], true)) }
      found && found[0]
    end

    # What a line from a to b would cut: [[number, chord]]. all: every lot it
    # crosses; otherwise the one that it covers most of.
    def crossed(lots, a, b, all = false)
      length = SurveyMath.distance(a, b)
      found = lots.flat_map do |id, l|
        stretches([l['points'], l['bulges']], a, b).map { |h, k| [id, [h, k], [k[:t], length].min - [h[:t], 0.0].max] }
      end
      found = found.select { |_, _, cover| cover > SMALL }
      found = [found.max_by(&:last)].compact unless all
      # One line cuts a lot once.
      found.group_by(&:first).map { |id, list| [id, list.max_by(&:last)[1]] }
    end

    # Adds a slice. The larger part keeps the number of the lot.
    def add(plan, a, b, all = false)
      lots, slices = evaluate(plan)
      cuts = crossed(lots, a, b, all)
      raise ArgumentError, 'Draw the line across a lot' if cuts.empty?
      number = highest(plan)
      made = cuts.map do |id, chord|
        l = lots[id]
        left, right = divide([l['points'], l['bulges']], chord).map { |q, w| SurveyMath.signed_area(q, w) }
        ends = chord.map { |h| h[:at] }
        ends.reverse! if right > left + 1e-9
        { 'a' => ends[0], 'b' => ends[1], 'of' => id, 'new' => (number += 1) }
      end
      checked(plan.merge('slices' => slices + made))
    end

    # Takes a slice away. The larger of the two lots keeps its number, and slices
    # that ended on it go on to the next line.
    def remove(plan, index)
      return remove_line(plan, index) if plan['slices'].all? { |s| line?(s) }
      lots = evaluate(plan)[0]
      a, b = (visible(plan, lots)[index] || []).max_by { |p, q| SurveyMath.distance(p, q) }
      raise ArgumentError, 'That line parts nothing any more' unless a
      sides = lots.keys.combination(2).find { |one, two| border(shape_of(lots[one]), shape_of(lots[two])).any? { |p, q| [p, q].all? { |c| TopoEdit.to_segment(c[0], c[1], a, b) < NEAR } } }
      raise ArgumentError, 'One side of that line belongs to no lot. Put that lot back first.' unless sides
      small, large = sides.sort_by { |n| lots[n]['area'] }
      give(plan, small, large)
    end

    def remove_line(plan, index)
      lots, slices = evaluate(plan)
      gone = slices[index]
      keep = gone['of']
      drop = gone['new']
      keep, drop = drop, keep if lots[drop]['area'] > lots[keep]['area']
      swap = ->(id) { id == drop ? keep : id }
      rest = slices.each_with_index.reject { |_, i| i == index }.map { |s, _| s.merge('of' => swap.call(s['of']), 'new' => swap.call(s['new'])) }
      out = plan.merge('root' => swap.call(plan['root']), 'rest' => rest_of(plan).map(&swap).uniq, 'slices' => [])
      rest.each do |s|
        now, done = evaluate(out)
        middle = [(s['a'][0] + s['b'][0]) / 2.0, (s['a'][1] + s['b'][1]) / 2.0]
        out = out.merge('slices' => done + [s.merge('of' => lot_at(now, middle) || s['of'])])
      end
      checked(out)
    end

    # Moves a slice sideways, to its left.
    def slide(plan, index, distance)
      s = plan['slices'][index]
      length = SurveyMath.distance(s['a'], s['b'])
      n = [-(s['b'][1] - s['a'][1]) / length * distance, (s['b'][0] - s['a'][0]) / length * distance]
      replace(plan, index, *[s['a'], s['b']].map { |p| [p[0] + n[0], p[1] + n[1]] })
    end

    # Gives a slice other ends.
    def replace(plan, index, a, b)
      raise ArgumentError, 'The line is too short' if SurveyMath.distance(a, b) < SMALL
      slices = plan['slices'].dup
      slices[index] = slices[index].merge('a' => a, 'b' => b)
      checked(plan.merge('slices' => slices))
    end

    # The same plan with the ends of its slices brought up to date.
    def checked(plan)
      plan.merge('slices' => evaluate(plan)[1])
    end

    # The slice that moves when a lot gets another area: the last that cut it.
    def slice_of(plan, number)
      parts = plan['slices'].reverse.each_with_object([number]) { |s, list| list << s['give'] if list.include?(s['to']) }
      list = plan['slices'].each_index.select { |i| (s = plan['slices'][i]) && line?(s) && (parts.include?(s['of']) || parts.include?(s['new'])) }
      return list.last if parts.size == 1
      shown = visible(plan)
      list.reverse.find { |i| shown[i] }
    end

    # Moves one slice so that a lot gets an exact area.
    def set_area(plan, number, area, index = nil)
      index ||= slice_of(plan, number) || raise(ArgumentError, 'Slice the parcel first')
      raise ArgumentError, 'Enter an area of more than 0' unless area && area >= SMALL
      size = lambda do |d|
        begin
          evaluate(slide(plan, index, d))[0][number]['area']
        rescue ArgumentError
          nil
        end
      end
      now = size.call(0.0)
      raise ArgumentError, 'That line lies outside its lot' unless now
      return plan if (now - area).abs < 1e-7
      way = [1e-4, -1e-4].find { |d| (z = size.call(d)) && (z - now) * (area - now) > 0 }
      raise ArgumentError, 'That line does not change this lot' unless way
      near, far = bracket(size, now < area, area, way < 0 ? -1.0 : 1.0)
      70.times do
        middle = (near + far) / 2.0
        z = size.call(middle)
        z && (z < area) == (now < area) ? near = middle : far = middle
      end
      out = slide(plan, index, near)
      return out if (evaluate(out)[0][number]['area'] - area).abs < 0.002
      raise ArgumentError, 'Moving that line cannot give exactly this area'
    end

    # The lots that share the remainder.
    def rest_of(plan)
      Array(plan['rest']) & numbers(plan)
    end

    # Gives a lot an area. With lots for the remainder, which share what is left in
    # proportion to their size, all others keep theirs;
    # without one, one line moves: index, or the last that cut the lot.
    def change_area(plan, number, area, index = nil)
      rest = rest_of(plan)
      return set_area(plan, number, area, index) if rest.empty?
      raise ArgumentError, 'This lot takes the remainder. Type the area of another lot.' if rest.include?(number)
      raise ArgumentError, 'Enter an area of more than 0' unless area && area >= SMALL
      wanted = evaluate(plan)[0].map { |id, l| [id, l['area']] }.to_h
      left = rest.inject(0.0) { |sum, id| sum + wanted[id] }
      room = wanted[number] + left
      if area > room - SMALL * rest.size
        raise ArgumentError, "Too big: this lot and the remainder have #{format('%.2f', room)} sq.m together, and the other lots keep their area"
      end
      wanted[number] = area
      rest.each { |id| wanted[id] *= (room - area) / left }
      share_out(plan, wanted)
    end

    # Moves the lines, each parallel to itself, until every lot has its area. In the
    # order of cutting: what a line parts off is the sum of the lots that lie there,
    # and later lines do not change that. So each line is worked out by itself, in the
    # lot it cuts.
    def share_out(plan, wanted)
      raise ArgumentError, 'Some lots were joined here. Untick the remainder, and type the areas one by one.' if plan['slices'].any? { |s| s.key?('give') }
      open = outs(plan)
      unless open.empty? # what was left out keeps its size too
        wanted = open.map { |id| [id, (left_out(plan, id) || raise(ArgumentError, 'The land that was left out is in the way'))['area']] }.to_h.merge(wanted)
        plan = plan.merge('slices' => plan['slices'].select { |s| line?(s) })
        out = share_out(plan, wanted)
        return checked(out.merge('slices' => out['slices'] + open.map { |id| { 'out' => id } }))
      end
      rest = rest_of(plan)[0]
      now = { plan['root'] => counterclockwise(plan['points'], plan['bulges']) }
      done = plan['slices'].each_with_index.map do |s, i|
        later = plan['slices'].drop(i + 1)
        sides = [s['new'], s['of']].map { |id| [id, family(later, id)] }
        id, lots = sides.find { |_, list| !list.include?(rest) }
        points, bulges = now[s['of']]
        small = { 'points' => points, 'bulges' => bulges, 'root' => s['of'], 'slices' => [s] }
        small = part_off(small, 0, id, lots.inject(0.0) { |sum, n| sum + wanted[n] })
        evaluate(small)[0].each { |n, l| now[n] = [l['points'], l['bulges']] }
        small['slices'][0]
      end
      out = checked(plan.merge('slices' => done))
      return out if evaluate(out)[0].all? { |n, l| (l['area'] - wanted[n]).abs < 0.002 }
      raise ArgumentError, 'The lines cannot be moved so that the other lots keep their area'
    end

    # A lot and all that later slices cut from it.
    def family(slices, number)
      slices.each_with_object([number]) { |s, list| list << s['new'] if list.include?(s['of']) }
    end

    # Moves the last slice so that the lot on one side gets an area.
    def part_off(plan, index, number, area)
      set_area(plan, number, area, index)
    rescue ArgumentError
      search_off(plan, index, number, area)
    end

    # The same when the line lies outside its lot now, or something is in the way:
    # looks over the whole width of the lot, nearest place first.
    def search_off(plan, index, number, area)
      s = plan['slices'][index]
      lot = evaluate(plan.merge('slices' => plan['slices'].take(index)))[0][s['of']]
      length = SurveyMath.distance(s['a'], s['b'])
      n = [-(s['b'][1] - s['a'][1]) / length, (s['b'][0] - s['a'][0]) / length]
      across = SurveyMath.outline(lot['points'], lot['bulges'], true).map { |p| (p[0] - s['a'][0]) * n[0] + (p[1] - s['a'][1]) * n[1] }
      from, to = across.minmax
      gap = lambda do |d|
        begin
          evaluate(slide(plan, index, d))[0][number]['area'] - area
        rescue ArgumentError
          nil
        end
      end
      tries = (0..400).map { |k| from + (to - from) * k / 400.0 }.map { |d| [d, gap.call(d)] }.select(&:last)
      pairs = tries.each_cons(2).select { |a, b| (a[1] <= 0) != (b[1] <= 0) }
      pairs.sort_by { |a, b| [a[0].abs, b[0].abs].min }.each do |a, b|
        near = a[0]
        far = b[0]
        60.times do
          middle = (near + far) / 2.0
          z = gap.call(middle)
          z && (z <= 0) == (a[1] <= 0) ? near = middle : far = middle
        end
        found = gap.call(near)
        return slide(plan, index, near) if found && found.abs < 0.002
      end
      raise ArgumentError, 'There is no room to keep the area of the other lots with lines in these directions'
    end

    # Two shifts with the wanted area between them.
    def bracket(size, growing, area, way)
      good = 0.0
      step = 0.5
      limit = nil # nearest shift that is not possible
      200.times do
        try = good + step * way
        z = size.call(try)
        if z.nil?
          limit = try
          step /= 2.0
        elsif growing ? z >= area : z <= area
          return [good, try]
        else
          good = try
          step = limit ? (limit - good).abs / 2.0 : step * 2.0
        end
        break if step < 1e-7
      end
      raise ArgumentError, 'There is no room for that area: another line or the boundary is in the way'
    end

    def middle_of(lot)
      n = lot['points'].size.to_f
      [0, 1].map { |k| lot['points'].inject(0.0) { |s, p| s + p[k] } / n }
    end

    # A plan from lots that lie next to each other in order, as Subdivide.split
    # gives them, each with the line that ends it.
    def from_lots(points, bulges, pieces)
      last = pieces.size
      plan = { 'points' => points, 'bulges' => bulges, 'root' => last, 'slices' => [] }
      pieces[0...-1].each_with_index do |piece, i|
        ends = piece['cut']
        both = [ends, ends.reverse].map do |a, b|
          tried = plan.merge('slices' => plan['slices'] + [{ 'a' => a, 'b' => b, 'of' => last, 'new' => i + 1 }])
          begin
            made = evaluate(tried)[0][i + 1]
            [tried, (made['area'] - piece['area']).abs, SurveyMath.distance(middle_of(made), middle_of(piece))]
          rescue ArgumentError
            nil
          end
        end
        # The side where the lot lies: with equal areas only its place tells.
        best = both.compact.min_by(&:last)
        raise ArgumentError, 'This parcel cannot be divided that way. Slice it by hand.' if best.nil? || best[1] > [piece['area'] * 0.01, 0.05].max
        plan = best[0]
        plan = set_area(plan, i + 1, piece['area'], i) if best[1] > 1e-7
      end
      checked(plan)
    end
  end
end
