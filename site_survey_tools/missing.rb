# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Works out what is missing in the table of a closed lot. All sides together lead back
  # to corner 1, which gives two equations: so two values can be found, whichever they are.
  #   Missing.solve(courses, factor) -> [answer], one or more:
  #     'fill'  => [{ 'at' => row or nil for a new one, 'bearing' =>, 'distance' => }]
  #     'rows'  => the courses with these filled in
  #     'exact' => in each of 'fill', the same values with all decimals
  #     'gap'   => metres left open, when only one value was missing
  #     'weak'  => true if a small error in a bearing gives a large one in a length
  # Lengths are in units of factor metres.
  module Missing
    SMALL = 0.001 # metres
    LOOSE = 0.02  # metres that rounding of the other sides may take away
    WEAK = Math.sin(3.0 * Math::PI / 180.0)

    module_function

    def blank?(value)
      ['', '?'].include?(value.to_s.strip)
    end

    def empty?(row)
      row['keep'].nil? && row['bearing'].to_s.strip.empty? && row['distance'].to_s.strip.empty?
    end

    # What is missing in a row: %w[bearing distance], one of them, or [].
    def gaps_of(row)
      return [] unless row['keep'].nil?
      # A curve without a bearing goes on straight from the side before it.
      curve = row['type'].to_s.downcase.start_with?('c')
      list = []
      list << 'bearing' if curve ? row['bearing'].to_s.strip == '?' : blank?(row['bearing'])
      list << 'distance' if blank?(row['distance'])
      list
    end

    # [[number of the row, 'bearing' or 'distance'], ...]. Empty rows count between others only.
    def unknowns(courses)
      full = courses.each_index.reject { |i| empty?(courses[i]) }
      return [] if full.empty?
      (full.first..full.last).flat_map { |i| gaps_of(courses[i]).map { |what| [i, what] } }
    end

    def solve(courses, factor = 1.0)
      open = unknowns(courses)
      check(courses, open)
      used = courses.each_index.reject { |i| empty?(courses[i]) && open.none? { |k, _| k == i } }
      raise ArgumentError, 'Type the bearings and lengths that you know first' if used.size - open.map(&:first).uniq.size < 1
      if open.empty? # a whole side was left out: before the others if that row is empty
        whole = true
        spot = used.first > 0 ? used.first - 1 : used.last + 1
        added = spot == courses.size
        courses += [{ 'type' => 'line' }] if added
        used = (used + [spot]).sort
        open = [[spot, 'bearing'], [spot, 'distance']]
      end
      known = vectors(courses, used, open, factor)
      rest = [0, 1].map { |k| -known.values.inject(0.0) { |sum, v| sum + v[:sum][k] } }
      raise ArgumentError, 'Nothing is missing: the sides meet already' if whole && Math.hypot(*rest) < SMALL
      found = find(open, known, rest)
      refused = nil
      made = found.map do |sides, weak|
        begin
          answer(courses, used, sides, weak, factor, added)
        rescue ArgumentError => e # a chord longer than its curve allows
          refused = e.message.sub(/\ACourse (\d+)/) { "Row #{used[Regexp.last_match(1).to_i - 1] + 1}" }
          nil
        end
      end.compact
      made.empty? ? raise(ArgumentError, "This cannot close. #{refused}") : made
    end

    def check(courses, open)
      raise ArgumentError, "#{open.size} values are missing, and two can be worked out. Type #{open.size - 2} more." if open.size > 2
      courses.each_with_index do |c, i|
        what = open.select { |k, _| k == i }.map(&:last)
        next if what.empty?
        type = c['type'].to_s.downcase
        raise ArgumentError, "Row #{i + 1}: a tie is not part of the lot, so what is missing in it cannot be worked out" if type.start_with?('t')
        next unless type.start_with?('c')
        raise ArgumentError, "Row #{i + 1}: type the radius of the curve" if blank?(c['radius'])
        raise ArgumentError, "Row #{i + 1}: choose Chord for a curve that has something missing" unless SurveyMath.curve_measure(c['measure']) == 'chord'
      end
    end

    # For every side in use: :sum what it adds as far as it is known, :way its direction,
    # :long its length in metres. All sides go through the same reader as a full table.
    def vectors(courses, used, open, factor)
      holes = open.each_with_object({}) { |(i, what), all| (all[i] ||= []) << what }
      ties = used.select { |i| courses[i]['type'].to_s.downcase.start_with?('t') }
      before = nil
      stand_in = used.map do |i|
        c = courses[i]
        curve = c['type'].to_s.downcase.start_with?('c')
        if curve && SurveyMath.tangent?(c['bearing']) && holes.key?(before) && holes[before].include?('bearing')
          raise ArgumentError, "Row #{i + 1}: type the bearing of the curve, as that of the side before it is missing"
        end
        before = i
        next c unless holes[i]
        filled = {}
        filled['bearing'] = '0' if holes[i].include?('bearing')
        filled['distance'] = SurveyMath.plain(curve ? SurveyMath.number(c['radius']) || 1.0 : 1.0) if holes[i].include?('distance')
        c.merge(filled)
      end
      points = begin
        SurveyMath.traverse(stand_in, [0.0, 0.0], factor)['points']
      rescue ArgumentError => e # it numbers the rows in use
        raise ArgumentError, e.message.sub(/\ACourse (\d+)/) { "Row #{used[Regexp.last_match(1).to_i - 1] + 1}" }
      end
      (used - ties).each_with_index.each_with_object({}) do |(i, k), all|
        step = [points[k + 1][0] - points[k][0], points[k + 1][1] - points[k][1]]
        long = Math.hypot(*step)
        lacks = holes[i] || []
        all[i] = { sum: lacks.empty? ? step : [0.0, 0.0], way: lacks.include?('bearing') ? nil : [step[0] / long, step[1] / long],
                   long: lacks.include?('distance') ? nil : long }
      end
    end

    # [[{ row => [east, north] }, weak], ...]
    def find(open, known, rest)
      rows = open.map(&:first).uniq
      a = rows[0]
      return [[{ a => alone(open, known[a], rest, a) }, false]] if rows.size == 1
      b = rows[1]
      one = known[a]
      two = known[b]
      if one[:way] && two[:way]
        [lengths(a, b, one[:way], two[:way], rest)]
      elsif one[:way]
        mixed(one[:way], two[:long], rest, a).map { |v, w| [{ a => v, b => w }, false] }
      elsif two[:way]
        mixed(two[:way], one[:long], rest, b).map { |v, w| [{ b => v, a => w }, false] }
      else
        bearings(one[:long], two[:long], rest).map { |v, w| [{ a => v, b => w }, false] }
      end
    end

    def times(v, k)
      [v[0] * k, v[1] * k]
    end

    def minus(v, w)
      [v[0] - w[0], v[1] - w[1]]
    end

    # One side has something missing, and the others tell what it must be.
    def alone(open, side, rest, row)
      far = Math.hypot(*rest)
      raise ArgumentError, "Row #{row + 1}: the other sides meet already, so there is no room for this one" if far < SMALL
      return rest if open.size == 2
      return times(rest, side[:long] / far) if side[:long]
      long = rest[0] * side[:way][0] + rest[1] * side[:way][1]
      backwards(row, long) if long < SMALL
      times(side[:way], long)
    end

    def backwards(row, long)
      raise ArgumentError, "Row #{row + 1} would get a length of #{format('%.2f', long)} m. Its bearing probably runs the other way (N for S and E for W), or another side is wrong."
    end

    # Two lengths: where two directions cross.
    def lengths(a, b, u, v, rest)
      across = u[0] * v[1] - u[1] * v[0]
      raise ArgumentError, "Rows #{a + 1} and #{b + 1} run the same way, so many lengths would fit. Type one of them." if across.abs < 1e-4
      x = (rest[0] * v[1] - rest[1] * v[0]) / across
      y = (u[0] * rest[1] - u[1] * rest[0]) / across
      backwards(a, x) if x < SMALL
      backwards(b, y) if y < SMALL
      [{ a => times(u, x), b => times(v, y) }, across.abs < WEAK]
    end

    # The length of one side and the bearing of another: where a line cuts a circle.
    def mixed(way, long, rest, row)
      along = rest[0] * way[0] + rest[1] * way[1]
      off = (rest[0] * way[1] - rest[1] * way[0]).abs
      if off > long + LOOSE
        raise ArgumentError, "This cannot close: the side of #{format('%.2f', long)} m without a bearing is #{format('%.2f', off - long)} m too short. Check the other sides."
      end
      half = Math.sqrt([long * long - off * off, 0.0].max)
      sizes = half < SMALL ? [along] : [along - half, along + half]
      fits = sizes.select { |x| x >= SMALL }
      backwards(row, sizes.last) if fits.empty?
      fits.map { |x| [times(way, x), minus(rest, times(way, x))] }
    end

    # Two bearings: a triangle of which all sides are known, on either side.
    def bearings(one, two, rest)
      far = Math.hypot(*rest)
      raise ArgumentError, 'The other sides meet already, so any two opposite bearings would fit. Type one of them.' if far < SMALL
      short = [far - (one + two), (one - two).abs - far].max
      if short > LOOSE
        why = far > one + two ? 'the two sides without a bearing are too short' : 'one of the two sides without a bearing is too long'
        raise ArgumentError, "This cannot close: #{why}, by #{format('%.2f', short)} m. Check the lengths."
      end
      along = (far * far + one * one - two * two) / (2.0 * far)
      half = Math.sqrt([one * one - along * along, 0.0].max)
      ahead = times(rest, 1.0 / far)
      (half < SMALL ? [0.0] : [half, -half]).map do |h|
        v = [ahead[0] * along - ahead[1] * h, ahead[1] * along + ahead[0] * h]
        [v, minus(rest, v)]
      end
    end

    # The rows as they read then.
    def answer(courses, used, sides, weak, factor, added)
      rows = courses.map(&:dup)
      fill = sides.sort.map do |i, v|
        long = Math.hypot(*v)
        lacks = gaps_of(courses[i])
        got = { 'at' => added ? nil : i }
        got['bearing'] = SurveyMath.format_bearing(SurveyMath.azimuth([0.0, 0.0], v)) if lacks.include?('bearing')
        got['distance'] = format(factor < 0.01 ? '%.1f' : '%.3f', long / factor) if lacks.include?('distance')
        # Shown rounded, but used with all decimals: then the known sides stay as they are.
        exact = { 'bearing' => format('%.10f', SurveyMath.azimuth([0.0, 0.0], v)), 'distance' => format('%.10f', long / factor) }.select { |k, _| got[k] }
        rows[i].merge!(exact)
        got.merge('exact' => exact)
      end
      rows = used.map { |i| rows[i] }
      shape = SurveyMath.traverse(rows, [0.0, 0.0], factor)
      { 'fill' => fill, 'rows' => rows, 'found' => sides.keys.map { |i| used.index(i) }, 'weak' => weak, 'shape' => shape,
        'gap' => SurveyMath.distance(shape['points'].first, shape['points'].last) }
    end
  end
end
