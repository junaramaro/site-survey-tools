# encoding: UTF-8
# frozen_string_literal: true

# Survey math. Pure Ruby: all coordinates are [easting, northing] in metres.
module SiteSurveyTools
  module SurveyMath
    UNIT_TO_M = { 'm' => 1.0, 'ft' => 0.3048, 'usft' => 1200.0 / 3937.0, 'mm' => 0.001 }.freeze

    module_function

    # 200.0 as "200", 187.5 as "187.5".
    def plain(number)
      number == number.to_i ? number.to_i.to_s : number.to_s
    end

    def unit_factor(unit)
      UNIT_TO_M[unit.to_s] || 1.0
    end

    # Reads a number, or returns nil. A comma is a thousands separator in
    # 1,234.5 and a decimal comma in 12,5 or 0,050.
    def number(text)
      s = text.to_s.strip
      if s =~ /\A[-+]?[1-9]\d{0,2}(,\d{3})+(\.\d*)?\z/
        s = s.delete(',')
      elsif s.count(',') == 1 && !s.include?('.')
        s = s.tr(',', '.')
      end
      return nil unless s =~ /\A[-+]?(\d+(\.\d*)?|\.\d+)([eE][-+]?\d+)?\z/
      s.to_f
    end

    # Returns an azimuth in degrees (clockwise from north).
    # Accepts N 45°30'15" E, N45-30-15E, S 10.5 W, "Due North", or an azimuth
    # such as 123.456 or 123-27-21.
    def parse_bearing(text)
      s = text.to_s.upcase.strip.gsub(/\.(?!\d)/, ' ').strip
      s = s.sub(/\ADUE\s*/, '')
      s = s.gsub('NORTH', 'N').gsub('SOUTH', 'S').gsub('EAST', 'E').gsub('WEST', 'W').strip
      cardinal = { 'N' => 0.0, 'E' => 90.0, 'S' => 180.0, 'W' => 270.0 }
      return cardinal[s] if cardinal.key?(s)

      if (m = s.match(/\A([NS])\s*(\d.*?)\s*([EW])\z/))
        angle = dms(m[2], text)
        raise ArgumentError, "Bearing angle over 90°: #{text}" if angle > 90.0 + 1e-9
        az = if m[1] == 'N'
               m[3] == 'E' ? angle : 360.0 - angle
             else
               m[3] == 'E' ? 180.0 - angle : 180.0 + angle
             end
        return az % 360.0
      end

      if (m = s.match(/\A(?:AZ(?:IMUTH)?\s*)?(\d.*)\z/)) && m[1] !~ /[NSEW]\s*\z/
        angle = dms(m[1], text)
        raise ArgumentError, "Azimuth over 360°: #{text}" if angle > 360.0
        return angle % 360.0
      end

      raise ArgumentError, "Cannot read bearing: '#{text}'"
    end

    def dms(body, original)
      parts = body.scan(/\d+(?:\.\d+)?/).map(&:to_f)
      if parts.empty? || parts.size > 3 || parts.drop(1).any? { |v| v >= 60.0 }
        raise ArgumentError, "Cannot read angle: '#{original}'"
      end
      parts[0] + (parts[1] || 0.0) / 60.0 + (parts[2] || 0.0) / 3600.0
    end

    # decimals: digits after the seconds.
    def format_bearing(azimuth, decimals = 0)
      az = azimuth % 360.0
      ns, ew, angle =
        if az <= 90.0
          ['N', 'E', az]
        elsif az <= 180.0
          ['S', 'E', 180.0 - az]
        elsif az <= 270.0
          ['S', 'W', az - 180.0]
        else
          ['N', 'W', 360.0 - az]
        end
      scale = 10**decimals
      total, part = (angle * 3600.0 * scale).round.divmod(scale)
      d, rest = total.divmod(3600)
      m, s = rest.divmod(60)
      fraction = decimals > 0 ? format(".%0#{decimals}d", part) : ''
      format("%s %d°%02d'%02d%s\" %s", ns, d, m, s, fraction, ew)
    end

    # A form field: blank gives the default, anything unreadable is an error.
    def field(text, label, default = nil)
      return default if text.to_s.strip.empty?
      number(text) || raise(ArgumentError, "#{label} is not a number: #{text}")
    end

    def distance(a, b)
      Math.hypot(b[0] - a[0], b[1] - a[1])
    end

    def azimuth(a, b)
      (Math.atan2(b[0] - a[0], b[1] - a[1]) * 180.0 / Math::PI) % 360.0
    end

    def offset(point, az, dist)
      r = az * Math::PI / 180.0
      [point[0] + dist * Math.sin(r), point[1] + dist * Math.cos(r)]
    end

    # How a curve's size is given, besides its radius.
    def curve_measure(text)
      case text.to_s.strip.downcase
      when '', /\Ach/ then 'chord'
      when /\Aarc/ then 'arc'
      when /\A(angle|delta|central)/ then 'angle'
      else raise ArgumentError, "Curve measure must be Chord, Arc or Angle, not '#{text}'"
      end
    end

    # Central angle in radians. value is a chord or arc length in metres, or
    # for 'angle' the angle as text (90, 90-30-00, 90°30'00").
    # A chord always means the minor arc; arc and angle may exceed 180°.
    def curve_sweep(measure, value, radius)
      raise ArgumentError, 'Radius must be a positive number' unless radius > 0
      case measure
      when 'chord'
        if value > 2.0 * radius + 1e-6
          raise ArgumentError, "Radius #{radius.round(3)} m is too small for chord #{value.round(3)} m"
        end
        2.0 * Math.asin([value / (2.0 * radius), 1.0].min)
      when 'arc'
        sweep = value / radius
        raise ArgumentError, 'Arc length is a full circle or more for this radius' if sweep >= 2.0 * Math::PI
        sweep
      else
        degrees = dms(value.to_s, value)
        unless degrees > 0 && degrees < 360
          raise ArgumentError, 'Central angle must be between 0° and 360°'
        end
        degrees * Math::PI / 180.0
      end
    end

    def tangent?(bearing)
      ['', 'T', 'TAN', 'TANGENT'].include?(bearing.to_s.strip.upcase)
    end

    def sweep(bulge)
      4.0 * Math.atan(bulge)
    end

    def arc_radius(a, b, bulge)
      distance(a, b) / (2.0 * Math.sin(sweep(bulge).abs / 2.0))
    end

    def segment_length(a, b, bulge)
      return distance(a, b) if bulge.abs < 1e-9
      arc_radius(a, b, bulge) * sweep(bulge).abs
    end

    # Points along a segment, including both ends.
    def segment_points(a, b, bulge, step_deg = 5.0)
      chord = distance(a, b)
      return [a, b] if bulge.abs < 1e-9 || chord < 1e-9
      delta = sweep(bulge)
      left = [-(b[1] - a[1]) / chord, (b[0] - a[0]) / chord]
      h = (chord / 2.0) / Math.tan(delta / 2.0)
      center = [(a[0] + b[0]) / 2.0 + left[0] * h, (a[1] + b[1]) / 2.0 + left[1] * h]
      radius = arc_radius(a, b, bulge)
      start = Math.atan2(a[1] - center[1], a[0] - center[0])
      n = [(delta.abs * 180.0 / Math::PI / step_deg).ceil, 2].max
      pts = (0..n).map do |i|
        t = start + delta * i / n
        [center[0] + radius * Math.cos(t), center[1] + radius * Math.sin(t)]
      end
      pts[0] = a
      pts[-1] = b
      pts
    end

    # courses: [{'type'=>'line'|'curve'|'tie', 'bearing'=>String, 'distance'=>Numeric/String,
    #            'radius'=>..., 'side'=>'L'|'R', 'measure'=>'chord'|'arc'|'angle'}]
    # For a curve, 'distance' holds the chord length, arc length or central angle,
    # and 'bearing' is the chord bearing, or blank for a curve tangent to the
    # previous course.
    # Tie courses move from the reference monument to corner 1.
    def traverse(courses, start = [0.0, 0.0], factor = 1.0)
      point = start
      tie = []
      points = nil
      bulges = []
      heading = nil # direction of travel at the end of the previous boundary course
      courses.each_with_index do |c, i|
        begin
          type = c['type'].to_s.downcase
          type = 'line' if type.empty?
          curve = type.start_with?('c')
          measure = curve ? curve_measure(c['measure']) : 'chord'
          dist = nil
          unless measure == 'angle'
            dist = number(c['distance'])
            raise ArgumentError, 'Distance must be a positive number' unless dist && dist > 0
            dist *= factor
          end

          bulge = 0.0
          if curve
            radius = number(c['radius'])
            raise ArgumentError, 'Curve needs a radius' unless radius
            radius *= factor
            delta = curve_sweep(measure, dist || c['distance'], radius)
            turn = c['side'].to_s.upcase.start_with?('L') ? -1.0 : 1.0 # azimuths grow turning right
            half = delta * 90.0 / Math::PI
            if tangent?(c['bearing'])
              raise ArgumentError, 'A tangent curve needs a line or curve before it' unless heading
              az = (heading + turn * half) % 360.0
            else
              az = parse_bearing(c['bearing'])
            end
            dist = 2.0 * radius * Math.sin(delta / 2.0) # chord
            bulge = -turn * Math.tan(delta / 4.0)
            exit_heading = (az + turn * half) % 360.0
          else
            az = parse_bearing(c['bearing'])
            exit_heading = az
          end

          nxt = offset(point, az, dist)
          if type.start_with?('t')
            raise ArgumentError, 'Tie lines must come before the boundary courses' if points
            tie << point if tie.empty?
            tie << nxt
          else
            points ||= [point]
            bulges << bulge
            points << nxt
            heading = exit_heading
          end
          point = nxt
        rescue ArgumentError => e
          raise ArgumentError, "Course #{i + 1}: #{e.message}"
        end
      end
      raise ArgumentError, 'No boundary courses entered' unless points
      { 'points' => points, 'bulges' => bulges, 'tie' => tie }
    end

    # The sides of a line as rows of the table. exact: with all decimals, in units of
    # factor metres.
    def rows_of(points, bulges, closed, factor = 1.0, exact = false)
      (0...(closed ? points.size : points.size - 1)).map do |i|
        a = points[i]
        b = points[(i + 1) % points.size]
        bulge = bulges[i] || 0.0
        number = ->(v) { format(exact ? '%.10f' : '%.3f', v / factor) }
        row = { 'type' => 'line', 'bearing' => exact ? format('%.10f', azimuth(a, b)) : format_bearing(azimuth(a, b)), 'distance' => number.call(distance(a, b)) }
        next row if bulge.abs < 1e-9
        # The chord tells an arc only up to half a circle.
        wide = bulge.abs > 0.95
        row['distance'] = number.call(segment_length(a, b, bulge)) if wide
        row.merge('type' => 'curve', 'radius' => number.call(arc_radius(a, b, bulge)), 'side' => bulge > 0 ? 'L' : 'R', 'measure' => wide ? 'arc' : 'chord')
      end
    end

    # The straight side that would close an open line: [bearing, length], or nil when
    # there is nothing to close.
    def missing_side(points)
      gap = distance(points.last, points.first)
      return nil if points.size < 3 || gap < 0.001
      [format_bearing(azimuth(points.last, points.first)), gap]
    end

    # Closes a traverse. The last point is expected to return to the first.
    # Returns { points (without the repeated end), bulges, closed, misclosure, precision }.
    # A gap larger than 1/100 of the perimeter is treated as an open line.
    def close_traverse(points, bulges, adjust)
      lengths = bulges.each_index.map { |i| segment_length(points[i], points[i + 1], bulges[i]) }
      total = lengths.inject(0.0, :+)
      gap = distance(points.first, points.last)
      if points.size < 3 || (points.size == 3 && bulges.all? { |b| b.abs < 1e-9 }) || gap > total / 100.0
        return { 'points' => points, 'bulges' => bulges, 'closed' => false,
                 'misclosure' => gap, 'precision' => nil }
      end

      adjusted = points.map(&:dup)
      if adjust && gap > 0
        ex = points.last[0] - points.first[0]
        ey = points.last[1] - points.first[1]
        run = 0.0
        (1...points.size).each do |i|
          run += lengths[i - 1]
          adjusted[i] = [points[i][0] - ex * run / total, points[i][1] - ey * run / total]
        end
      end
      # Leave a visible gap closed by a final straight side if not adjusting.
      if !adjust && gap > 0.001
        closed_bulges = bulges + [0.0]
        closed_points = adjusted
      else
        closed_bulges = bulges
        closed_points = adjusted[0...-1]
      end
      { 'points' => closed_points, 'bulges' => closed_bulges, 'closed' => true,
        'misclosure' => gap, 'precision' => gap > 1e-6 ? total / gap : nil }
    end

    # Signed area, positive when counter-clockwise. Includes arc segments.
    def signed_area(points, bulges)
      return 0.0 if points.size < 2
      o = points.first
      sum = 0.0
      points.each_with_index do |a, i|
        b = points[(i + 1) % points.size]
        sum += ((a[0] - o[0]) * (b[1] - o[1]) - (b[0] - o[0]) * (a[1] - o[1])) / 2.0
        bulge = bulges[i] || 0.0
        next if bulge.abs < 1e-9
        d = sweep(bulge)
        r = arc_radius(a, b, bulge)
        sum += r * r / 2.0 * (d - Math.sin(d))
      end
      sum
    end

    def perimeter(points, bulges, closed)
      count = closed ? points.size : points.size - 1
      (0...count).inject(0.0) do |s, i|
        s + segment_length(points[i], points[(i + 1) % points.size], bulges[i] || 0.0)
      end
    end

    # Outline of a closed boundary with arcs broken into straight pieces, each
    # turning at most 5 degrees and, if given, no longer than length.
    def outline(points, bulges, closed, length = nil)
      count = closed ? points.size : points.size - 1
      out = []
      (0...count).each do |i|
        a = points[i]
        b = points[(i + 1) % points.size]
        bulge = bulges[i] || 0.0
        step = 5.0
        if length && bulge.abs >= 1e-9 && distance(a, b) > 1e-9
          step = [step, length / arc_radius(a, b, bulge) * 180.0 / Math::PI].min
        end
        seg = segment_points(a, b, bulge, [step, 0.5].max)
        out.concat(seg[0...-1])
      end
      out << points.last unless closed
      out
    end
  end
end
