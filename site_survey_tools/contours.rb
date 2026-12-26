# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Main contours and the sub contours between them: their spacing, and lines with a
  # thickness. SketchUp draws all edges with one thickness, so a thicker line is a narrow
  # flat strip that lies on the ground.
  module Contours
    MOST_PIECES = 12_000 # points of strips in one ground; with more, lines stay edges
    # Dashes in mm on paper: line, gap, ... A dot is as long as the line is thick.
    DASHES = {
      'Short dash' => [2, 1], 'Dash' => [4, 2], 'Dot' => [0, 1], 'Dash dot' => [4, 1.5, 0, 1.5],
      'Dash double-dot' => [4, 1.5, 0, 1.5, 0, 1.5], 'Dash triple-dot' => [4, 1.5, 0, 1.5, 0, 1.5, 0, 1.5],
      'Double-dash dot' => [4, 1.5, 4, 1.5, 0, 1.5], 'Double-dash double-dot' => [4, 1.5, 4, 1.5, 0, 1.5, 0, 1.5],
      'Double-dash triple-dot' => [4, 1.5, 4, 1.5, 0, 1.5, 0, 1.5, 0, 1.5],
      'Long-dash dash' => [12, 2, 3, 2], 'Long-dash double-dash' => [12, 2, 3, 2, 3, 2]
    }.freeze

    module_function

    # --- spacing

    # What was typed, as [spacing of the sub contours, main contour every so many].
    # Both are in metres. Without one of them there is only the other kind.
    def spacing(sub, main)
      sub = SurveyMath.field(sub, 'Sub contour spacing', 0.0)
      main = SurveyMath.field(main, 'Main contour spacing', sub * 5)
      raise ArgumentError, 'Contour spacing cannot be negative' if sub < 0 || main < 0
      return [main, 1] if sub.zero?
      return [sub, 0] if main.zero?
      times = main / sub
      unless times > 0.999999 && (times - times.round).abs < 1e-6
        near = [[times.floor, 1].max * sub, [times.ceil, 1].max * sub].uniq.map { |v| SurveyMath.plain(v.round(6)) }
        raise ArgumentError, "Main contours have to fall on sub contours. With a sub contour every #{SurveyMath.plain(sub)} m, use #{near.join(' or ')} m for the main ones."
      end
      [sub, times.round]
    end

    # The options of new ground, with spacing in metres turned into what is stored.
    def options(values)
      return values unless values.key?('main_interval')
      interval, every = spacing(values['contour_interval'], values['main_interval'])
      values.merge('contour_interval' => interval.to_s, 'major_every' => every.to_s)
    end

    # [sub, main] in metres of ground; 0 for none.
    def spacing_of(data)
      interval = data['contour_interval'].to_f
      every = every_of(data)
      return [0.0, 0.0] if interval <= 0
      return [0.0, interval] if every == 1
      [interval, every.zero? ? 0.0 : (interval * every).round(6)]
    end

    # 0: no main contours. Ground of older versions always had them.
    def every_of(data)
      every = data['major_every']
      every.nil? || every.to_i < 0 ? 5 : every.to_i
    end

    def main?(level, interval, every)
      every > 0 && ((level / interval).round % every).zero?
    end

    # --- strips

    def wide?(look)
      [true, false].any? { |main| width(look, main) > 0 }
    end

    # Metres in the model; 0 for a line of SketchUp.
    def width(look, main)
      SurveyMath.field(look[main ? 'major_width' : 'minor_width'], 'Line thickness', 0.0) * Looks.drawing_scale(look) / 1000.0
    end

    # The pieces of a line as [[left, right], ...] rows, broken into dashes. chain: points
    # [x, y, z, slope to x, slope to y]. A strip follows the slope to both sides.
    def strips(chain, width, pattern, scale)
      parts = pattern ? dashes(chain, pattern.map { |mm| [mm * scale / 1000.0, mm.zero? ? width : 0].max }) : [chain]
      parts.map { |part| sides(part, width / 2.0) }.compact
    end

    def sides(line, half)
      line = line.each_with_object([]) { |p, out| out << p if out.empty? || SurveyMath.distance(out.last, p) > 1e-4 }
      return nil if line.size < 2
      ring = line.size > 3 && SurveyMath.distance(line.first, line.last) < 1e-4
      line.each_index.map do |i|
        before = i > 0 ? line[i - 1] : (ring ? line[-2] : nil)
        after = i < line.size - 1 ? line[i + 1] : (ring ? line[1] : nil)
        across(before, line[i], after, half)
      end
    end

    # Left and right of a point, square to the line; at a bend to its middle.
    def across(before, at, after, half)
      ways = [before && Outline.unit(before, at), after && Outline.unit(at, after)].compact
      n = [-ways.map { |w| w[1] }.inject(:+), ways.map { |w| w[0] }.inject(:+)]
      long = Math.hypot(*n)
      n, long = [[-ways[0][1], ways[0][0]], 1.0] if long < 0.2 # it turns back
      # Longer at a bend, but never a spike.
      reach = half * [ways.size == 2 ? 2.0 / long : 1.0, 1.6].min
      n = n.map { |v| v / long * reach }
      [1, -1].map do |side|
        dx = n[0] * side
        dy = n[1] * side
        [at[0] + dx, at[1] + dy, at[2] + (at[3] || 0.0) * dx + (at[4] || 0.0) * dy]
      end
    end

    # Cuts a line into pieces: lengths of line and gap in turn, in metres.
    def dashes(chain, lengths)
      out = []
      k = 0
      left = lengths[0]
      piece = [chain[0]]
      chain.each_cons(2) do |a, b|
        long = SurveyMath.distance(a, b)
        done = 0.0
        while long - done > left
          done += left
          at = a.each_index.map { |i| a[i] + ((b[i] || a[i]) - a[i]) * done / long }
          out << piece + [at] if k.even?
          piece = [at]
          k = (k + 1) % lengths.size
          left = lengths[k]
          raise ArgumentError, 'Too many dashes' if out.size > MOST_PIECES
        end
        left -= long - done
        piece << b
      end
      out << piece if k.even?
      out
    end

    # --- drawing

    # What to draw for all contours of a ground: [[level, chains, main, { scale => strips
    # }], ...], and which of them would be too much to draw thick: nil, 'sub' or 'all'.
    def plan_all(lines, interval, every, look)
      lines = lines.map { |level, segments| [level, Tin.chains(segments)] }
      scales = wide?(look) ? Scales.sets : []
      scales = [nil] if scales.empty?
      plans = scales.map { |s| Looks.at_scale(s) { plan(lines, interval, every, look, MOST_PIECES / scales.size) } }
      list = lines.each_index.map do |i|
        level, chains, main = plans[0][0][i]
        [level, chains, main, scales.zip(plans.map { |p| p[0][i][3] }).to_h]
      end
      thin = plans.map(&:last).compact
      [list, thin.include?('all') ? 'all' : thin[0]]
    end

    # The same for one scale.
    def plan(lines, interval, every, look, most)
      list = lines.map do |level, chains|
        main = main?(level, interval, every)
        width = width(look, main)
        [level, chains, main, width > 0 ? pieces(chains, look, main, width) : []]
      end
      count = ->(main) { list.select { |l| l[2] == main }.map { |l| l[3].map(&:size).inject(0, :+) }.inject(0, :+) }
      mains = count.call(true)
      thin = mains > most ? 'all' : (mains + count.call(false) > most ? 'sub' : nil)
      list = list.map { |level, chains, main, made| [level, chains, main, thin == 'all' || (thin && !main) ? [] : made] } if thin
      [list, thin]
    end

    # One contour in its own group: chains of points, in metres; made: its strips for
    # every scale, or for nil when there is only one. at: to the model.
    def draw(group, chains, made, look, main, &at)
      chains.each { |chain| group.entities.add_edges(chain.map(&at)) }
      return if made.values.all?(&:empty?)
      # The strip takes the place of the edges. They stay, hidden, for older versions.
      group.entities.grep(Sketchup::Edge).each { |e| e.hidden = true }
      made.each do |scale, pieces|
        part = group.entities.add_group
        part.layer = Scales.tag(scale) if scale
        Looks.at_scale(scale) do
          pieces.empty? ? thin_line(part, chains, look, main, &at) : strip(part, pieces, look, main, width(look, main) * 0.15, &at)
        end
      end
    end

    # In place of a strip, at a scale where that would be too much.
    def thin_line(group, chains, look, main, &at)
      chains.each { |chain| group.entities.add_edges(chain.map(&at)) }
      colour = Looks.paint(look[main ? 'major_color' : 'minor_color'])
      group.entities.grep(Sketchup::Edge).each { |e| e.material = colour }
      group.name = 'Line'
    end

    # What to add to the outcome when lines stayed thin.
    def note(contours)
      thin = contours.compact.map { |c| c.get_attribute(Builder::DICT, 'thin') }.compact
      return '' if thin.empty?
      " #{thin.include?('all') ? 'Contours' : 'Sub contours'} stay normal lines here, since thick ones would make the model too heavy. Use a wider spacing to have them thick."
    end

    def pieces(chains, look, main, width)
      pattern = DASHES[look[main ? 'major_type' : 'contour_type']]
      chains.flat_map { |chain| strips(chain, width, pattern, Looks.drawing_scale(look)) }
    rescue ArgumentError # far too many dashes for this size: count them as too many
      Array.new(MOST_PIECES + 1) { [nil] }
    end

    def strip(group, made, look, main, lift, &at)
      mesh = Geom::PolygonMesh.new
      made.each do |rows|
        rows = rows.map { |pair| pair.map { |p| mesh.add_point(at.call([p[0], p[1], p[2] + lift])) } }
        rows.each_cons(2) do |a, b|
          # Two triangles, since the four corners need not be in one plane.
          [[a[0], a[1], b[1]], [a[0], b[1], b[0]]].each { |t| mesh.add_polygon(*t) if t.uniq.size == 3 }
        end
      end
      Builder.add_mesh(group.entities, mesh)
      group.entities.grep(Sketchup::Face).each { |f| f.reverse! if f.normal.z < 0 }
      group.entities.grep(Sketchup::Edge).each { |e| e.hidden = true }
      group.name = 'Strip'
      group.material = Looks.paint(look[main ? 'major_color' : 'minor_color'])
    end
  end
end
