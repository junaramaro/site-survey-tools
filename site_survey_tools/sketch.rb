# encoding: UTF-8
# frozen_string_literal: true

# An outline being drawn: straight sides and arcs, in plan. Pure Ruby, metres.
module SiteSurveyTools
  class Sketch
    # Clicks each shape needs. Lines and curves through points take any number.
    CLICKS = { 'line' => 1, 'rectangle' => 2, 'turned' => 3, 'polygon' => 2, 'circle' => 2, 'ellipse' => 3,
               'arc' => 3, 'centre_arc' => 3, 'tangent' => 1, 'fillet' => 1, 'curve' => nil }.freeze
    WHOLE = %w[rectangle turned polygon circle ellipse].freeze # closed by themselves

    attr_reader :points, :bulges, :closed, :clicks, :shape, :steps
    attr_accessor :settings

    # settings: 'sides', 'across' ('corner' or 'side'), 'radius' (for fillets)
    def initialize(shape = 'line', settings = {})
      @points = []
      @bulges = [] # one for each side
      @closed = false
      @clicks = [] # of the shape under way
      @steps = []  # sizes of @points before each step, for undo
      @settings = settings
      self.shape = shape
    end

    def shape=(name)
      raise ArgumentError, "Unknown shape: #{name}" unless CLICKS.key?(name)
      @shape = name
      @clicks = []
    end

    def empty?
      @points.empty?
    end

    # --- drawing -----------------------------------------------------------------

    # A click. Returns true when it finished a side or shape.
    def click(p)
      p = [p[0].to_f, p[1].to_f]
      return round_corner(nearest_corner(p), @settings['radius']) if @shape == 'fillet'
      raise ArgumentError, 'The outline is already closed. Clear it to draw another.' if @closed
      raise ArgumentError, 'Finish or clear the lines drawn so far first' if whole? && !@points.empty?
      if @points.empty? && @clicks.empty? && @shape == 'tangent'
        raise ArgumentError, 'A tangent arc continues a line: draw a line first'
      end
      @clicks << p
      made = trial(nil)
      return false unless @shape == 'curve' ? false : ready?
      take(made)
      true
    end

    def whole?
      WHOLE.include?(@shape)
    end

    # Shapes that go on from the end of the path need one click less.
    def needed
      n = CLICKS[@shape]
      return n if n.nil? || whole? || @shape == 'tangent'
      return @points.empty? ? 2 : 1 if @shape == 'line'
      @points.empty? ? n : n - 1
    end

    def ready?
      needed && @clicks.size >= needed
    end

    # Ends a curve through points.
    def finish_curve
      return false unless @shape == 'curve' && (@points.empty? ? @clicks.size > 1 : !@clicks.empty?)
      take(trial(nil))
      true
    end

    # What the clicks so far, with the mouse at p, would draw:
    # { 'points', 'bulges', 'closed' } or nil.
    def trial(p)
      c = @clicks + (p ? [[p[0].to_f, p[1].to_f]] : [])
      start = @points.last
      case @shape
      when 'line' then path([start, *c].compact)
      when 'curve' then path(Sketch.smooth([start, *c].compact))
      when 'rectangle' then c.size > 1 ? loop_of(Sketch.rectangle(c[0], c[1])) : nil
      when 'turned' then c.size > 1 ? turned(c) : nil
      when 'polygon' then c.size > 1 ? loop_of(regular(c[0], c[1])) : nil
      when 'circle' then c.size > 1 ? circle(c[0], c[1]) : nil
      when 'ellipse' then c.size > 1 ? ellipse(c) : nil
      when 'arc' then arc([start, *c].compact)
      when 'centre_arc' then centre_arc(start ? [c[0], start, *c.drop(1)] : c)
      when 'tangent' then c.empty? || start.nil? ? nil : tangent(c[0])
      end
    end

    # Adds sides from elsewhere, such as picked edges. Turns them round if their
    # other end fits.
    def append(points, bulges, closed)
      raise ArgumentError, 'The outline is already closed. Clear it to draw another.' if @closed
      if closed
        raise ArgumentError, 'Finish or clear the lines drawn so far first' unless @points.empty?
        return take('points' => points, 'bulges' => bulges, 'closed' => true)
      end
      unless @points.empty?
        ends = [points.first, points.last].map { |q| SurveyMath.distance(@points.last, q) }
        if ends[1] < ends[0]
          points = points.reverse
          bulges = bulges.reverse.map { |b| -b }
        end
        raise ArgumentError, format('There is a gap of %.3f m to that edge', ends.min) if ends.min > 0.01
      end
      take('points' => points, 'bulges' => bulges, 'closed' => false)
    end

    def take(part)
      return if part.nil?
      @steps << @points.size
      @clicks = []
      if part['closed']
        @points = part['points']
        @bulges = part['bulges']
        @closed = true
        return
      end
      joined = !@points.empty?
      @points.concat(joined ? part['points'].drop(1) : part['points'])
      @bulges.concat(part['bulges'])
      close if @points.size > 2 && SurveyMath.distance(@points.first, @points.last) < 0.005
    end

    # Joins the end to the beginning.
    def close
      raise ArgumentError, 'Draw at least two sides first' if @points.size < 3 && !(@points.size == 2 && @bulges.any? { |b| b.abs > 1e-9 })
      if SurveyMath.distance(@points.first, @points.last) < 0.005
        @points.pop
      else
        @bulges << 0.0
      end
      @closed = true
    end

    def undo
      return @clicks.pop unless @clicks.empty?
      size = @steps.pop
      return nil unless size
      @closed = false
      @points = @points.first(size)
      @bulges = @bulges.first([size - 1, 0].max)
      true
    end

    def clear
      @points = []
      @bulges = []
      @clicks = []
      @steps = []
      @closed = false
    end

    # --- shapes --------------------------------------------------------------------

    def path(points)
      return nil if points.size < 2
      { 'points' => points, 'bulges' => [0.0] * (points.size - 1), 'closed' => false }
    end

    def loop_of(points)
      { 'points' => points, 'bulges' => [0.0] * points.size, 'closed' => true }
    end

    def self.rectangle(a, b)
      raise ArgumentError, 'That rectangle is too small' if (a[0] - b[0]).abs < 0.01 || (a[1] - b[1]).abs < 0.01
      xs = [a[0], b[0]].minmax
      ys = [a[1], b[1]].minmax
      [[xs[0], ys[0]], [xs[1], ys[0]], [xs[1], ys[1]], [xs[0], ys[1]]]
    end

    # One side, then how deep.
    def turned(c)
      return path(c) if c.size < 3
      a, b, p = c
      length = SurveyMath.distance(a, b)
      raise ArgumentError, 'That rectangle is too small' if length < 0.01
      n = [-(b[1] - a[1]) / length, (b[0] - a[0]) / length]
      depth = (p[0] - a[0]) * n[0] + (p[1] - a[1]) * n[1]
      raise ArgumentError, 'That rectangle is too small' if depth.abs < 0.01
      loop_of([a, b, [b[0] + n[0] * depth, b[1] + n[1] * depth], [a[0] + n[0] * depth, a[1] + n[1] * depth]])
    end

    def regular(centre, p)
      sides = @settings['sides'] || 6
      radius = SurveyMath.distance(centre, p)
      raise ArgumentError, 'That polygon is too small' if radius < 0.01
      start = Math.atan2(p[1] - centre[1], p[0] - centre[0])
      if @settings['across'] == 'side' # the click is the middle of a side
        radius /= Math.cos(Math::PI / sides)
        start += Math::PI / sides
      end
      (0...sides).map do |i|
        turn = start + 2.0 * Math::PI * i / sides
        [centre[0] + radius * Math.cos(turn), centre[1] + radius * Math.sin(turn)]
      end
    end

    # Two half circles, so that it stays a true circle.
    def circle(centre, p)
      raise ArgumentError, 'That circle is too small' if SurveyMath.distance(centre, p) < 0.01
      { 'points' => [p, [2 * centre[0] - p[0], 2 * centre[1] - p[1]]], 'bulges' => [1.0, 1.0], 'closed' => true }
    end

    def ellipse(c)
      centre, p, q = c
      return path([centre, p]) unless q
      long = SurveyMath.distance(centre, p)
      raise ArgumentError, 'That ellipse is too small' if long < 0.01
      u = [(p[0] - centre[0]) / long, (p[1] - centre[1]) / long]
      short = ((q[0] - centre[0]) * -u[1] + (q[1] - centre[1]) * u[0]).abs
      raise ArgumentError, 'That ellipse is too small' if short < 0.01
      loop_of((0...48).map do |i|
        a = long * Math.cos(i * Math::PI / 24)
        b = short * Math.sin(i * Math::PI / 24)
        [centre[0] + u[0] * a - u[1] * b, centre[1] + u[1] * a + u[0] * b]
      end)
    end

    # Start, end, and a point the arc passes through.
    def arc(c)
      return path(c.first(2)) if c.size == 2
      return nil if c.size < 3
      a, b, m = c
      off = Earth.plan_area(a, b, m).abs * 2.0
      raise ArgumentError, 'That arc is too small' if SurveyMath.distance(a, b) < 0.01
      bulge = off < 1e-9 ? 0.0 : Builder.bulge_through(a, m, b)
      { 'points' => [a, b], 'bulges' => [bulge], 'closed' => false }
    end

    # Centre, start, and a point in the direction of the end.
    def centre_arc(c)
      return path(c.reverse) if c.size == 2 && c[0]
      return nil if c.size < 3
      o, a, p = c
      radius = SurveyMath.distance(o, a)
      raise ArgumentError, 'That arc is too small' if radius < 0.01 || SurveyMath.distance(o, p) < 1e-6
      from = Math.atan2(a[1] - o[1], a[0] - o[0])
      to = Math.atan2(p[1] - o[1], p[0] - o[0])
      turn = (to - from + Math::PI) % (2 * Math::PI) - Math::PI
      raise ArgumentError, 'That arc is too small' if turn.abs < 1e-4
      { 'points' => [a, [o[0] + radius * Math.cos(to), o[1] + radius * Math.sin(to)]], 'bulges' => [Math.tan(turn / 4.0)], 'closed' => false }
    end

    # Direction in which the path ends, in radians.
    def heading
      return nil if @points.size < 2
      a, b = @points.last(2)
      Math.atan2(b[1] - a[1], b[0] - a[0]) + SurveyMath.sweep(@bulges.last) / 2.0
    end

    def tangent(p)
      a = @points.last
      raise ArgumentError, 'A tangent arc continues a line: draw a line first' unless heading
      raise ArgumentError, 'That arc is too small' if SurveyMath.distance(a, p) < 0.01
      off = (Math.atan2(p[1] - a[1], p[0] - a[0]) - heading + Math::PI) % (2 * Math::PI) - Math::PI
      raise ArgumentError, 'The end lies straight behind the line' if off.abs > 3.13
      { 'points' => [a, p], 'bulges' => [Math.tan(off / 2.0)], 'closed' => false }
    end

    # A smooth line through points, as short straight pieces.
    def self.smooth(points, pieces = 8)
      return points if points.size < 3
      out = []
      (0...points.size - 1).each do |i|
        p1 = points[i]
        p2 = points[i + 1]
        p0 = i.zero? ? [2 * p1[0] - p2[0], 2 * p1[1] - p2[1]] : points[i - 1]
        p3 = points[i + 2] || [2 * p2[0] - p1[0], 2 * p2[1] - p1[1]]
        pieces.times do |k|
          t = k.to_f / pieces
          out << (0..1).map do |d|
            0.5 * (2 * p1[d] + (p2[d] - p0[d]) * t + (2 * p0[d] - 5 * p1[d] + 4 * p2[d] - p3[d]) * t * t +
                   (3 * p1[d] - p0[d] - 3 * p2[d] + p3[d]) * t * t * t)
          end
        end
      end
      out << points.last
    end

    # --- rounding a corner -------------------------------------------------------------

    def nearest_corner(p)
      places = @closed ? @points.each_index.to_a : (1...@points.size - 1).to_a
      raise ArgumentError, 'Draw a corner first' if places.empty?
      places.min_by { |i| SurveyMath.distance(@points[i], p) }
    end

    def round_corner(i, radius)
      raise ArgumentError, 'Enter the radius of the corner first' unless radius && radius > 0
      a = @points[i - 1]
      b = @points[i]
      c = @points[(i + 1) % @points.size]
      if @bulges[i - 1].abs > 1e-9 || @bulges[i].abs > 1e-9
        raise ArgumentError, 'Only a corner between two straight sides can be rounded'
      end
      la = SurveyMath.distance(a, b)
      lc = SurveyMath.distance(b, c)
      turn = (Math.atan2(c[1] - b[1], c[0] - b[0]) - Math.atan2(b[1] - a[1], b[0] - a[0]) + Math::PI) % (2 * Math::PI) - Math::PI
      raise ArgumentError, 'That corner is straight' if turn.abs < 1e-3 || turn.abs > 3.14
      back = radius * Math.tan(turn.abs / 2.0)
      raise ArgumentError, format('That radius does not fit: the most here is %.2f m', radius * [la, lc].min / back) if back > [la, lc].min - 1e-6
      from = [b[0] + (a[0] - b[0]) / la * back, b[1] + (a[1] - b[1]) / la * back]
      to = [b[0] + (c[0] - b[0]) / lc * back, b[1] + (c[1] - b[1]) / lc * back]
      @points = @points.dup
      @bulges = @bulges.dup
      @points[i, 1] = [from, to]
      @bulges.insert(i, Math.tan(turn / 4.0))
      @steps = [0] # undo clears from here on
      true
    end

    # --- results -----------------------------------------------------------------------

    def info
      length = @points.size < 2 ? 0.0 : SurveyMath.perimeter(@points, @bulges, @closed)
      { 'sides' => @bulges.size, 'closed' => @closed, 'length' => length,
        'area' => @closed ? SurveyMath.signed_area(@points, @bulges).abs : nil }
    end

    # Places where the outline crosses itself.
    def crossings
      return [] if @points.size < 3
      line = SurveyMath.outline(@points, @bulges, @closed)
      n = @closed ? line.size : line.size - 1
      found = []
      (0...n).each do |i|
        (i + 2...n).each do |j|
          next if @closed && i.zero? && j == n - 1
          t = TopoEdit.crossing(line[i], line[(i + 1) % line.size], line[j], line[(j + 1) % line.size])
          a = line[i]
          b = line[(i + 1) % line.size]
          found << [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t] if t
        end
      end
      found
    end
  end
end
