# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # How much detail ground gets, so that slow computers can keep up. The choice is
  # kept on the computer, not in the model:
  #   'light', 'medium'   fewer survey points, and an underside of one face
  #   'full'              every point
  #   'auto'              one of these, after a short test of the computer
  module Detail
    LEVELS = %w[light medium full].freeze
    POINTS = { 'light' => 3_000, 'medium' => 10_000 }.freeze
    KEY = 'SiteSurveyTools'
    # Milliseconds that the test may take for 'full' and for 'medium'. A laptop of
    # 2021 needs 37.
    FAST = 65.0
    SLOW = 115.0
    LONG = 30.0 # seconds from which a question comes first
    MOST = 30_000 # points that ground can have at all

    module_function

    def chosen
      found = Sketchup.read_default(KEY, 'detail').to_s
      LEVELS.include?(found) ? found : 'auto'
    end

    def choose(level)
      raise ArgumentError, "Unknown detail: #{level}" unless (LEVELS + ['auto']).include?(level)
      Sketchup.write_default(KEY, 'detail', level)
      return unless level == 'auto' # test again
      @speed = nil
      Sketchup.write_default(KEY, 'speed', '')
    end

    def level
      chosen == 'auto' ? suggested : chosen
    end

    def suggested
      return 'light' if speed > SLOW
      speed > FAST || processors < 3 ? 'medium' : 'full'
    end

    # Milliseconds for a small piece of the usual work. Kept with the name of the
    # computer, as settings can move to another one. A slow result is tested again
    # the next time, because the computer may only have been busy.
    def speed
      return @speed if @speed
      kept, name = Sketchup.read_default(KEY, 'speed').to_s.split('@', 2)
      kept = name == computer ? kept.to_f : 0.0
      return @speed = kept if kept > 0 && kept <= FAST
      @speed = kept > 0 ? [measure, kept].min : measure
      Sketchup.write_default(KEY, 'speed', "#{@speed.round(1)}@#{computer}")
      @speed
    rescue StandardError # never a reason to stop
      @speed = (FAST + SLOW) / 2.0
    end

    def computer
      (ENV['COMPUTERNAME'] || ENV['HOSTNAME']).to_s.gsub(/[^A-Za-z0-9_-]/, '')
    end

    def measure
      random = Random.new(1)
      places = Array.new(600) { [random.rand * 100.0, random.rand * 100.0] }
      Array.new(3) do
        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        Tin.triangulate(places)
        (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000.0
      end.min
    end

    def processors
      @processors ||= begin
        require 'etc'
        Etc.nprocessors
      rescue StandardError, LoadError
        4
      end
    end

    def state
      { 'chosen' => chosen, 'level' => level }
    end

    # Whether the underside of ground is drawn as one face.
    def one_face?
      level != 'full'
    end

    # Seconds that ground of this many points takes about: 35 for 20,000 where the
    # test takes 37.
    def seconds(points)
      points / 20_000.0 * 35.0 * speed / 37.0
    end

    # --- fewer points ------------------------------------------------------------

    # The detail for this many points: Full has a limit too.
    def level_for(points, wanted = level)
      wanted == 'full' && points > MOST ? 'medium' : wanted
    end

    # Survey points for a detail: [points, nil], or if some are left out
    # [points, { 'level', 'used', 'of', 'worst', 'average' }]. With a boundary, those
    # around it matter less.
    def reduce(points, boundary = nil, wanted = level)
      points = Tin.dedupe(points)
      wanted = level_for(points.size, wanted)
      limit = POINTS[wanted]
      return [points, nil] if limit.nil? || points.size <= limit
      near, far = boundary ? split(points, boundary) : [points, []]
      kept, worst, average = thin(near, limit)
      rest, = thin(far, limit / 4)
      # The first point stays first: the model's origin may come from it.
      out = [points[0]] + (kept + rest).reject { |p| p.equal?(points[0]) }
      [out, { 'level' => wanted, 'used' => out.size, 'of' => points.size, 'worst' => worst, 'average' => average }]
    rescue StandardError => e # odd data: better all points than none
      puts "SiteSurveyTools: detail: #{e.class}: #{e.message}" if Dialog.debug
      [points, nil]
    end

    def note(less)
      return nil unless less
      text = "Detail #{less['level']}: #{less['used']} of #{less['of']} survey points are used."
      return text unless less['worst']
      text + format(' At the others, the ground is %.3f m off at most and %.3f m on average.', less['worst'], less['average'])
    end

    def split(points, boundary)
      box = Earth.box(boundary)
      edge = [box[2] - box[0], box[3] - box[1]].max * 0.1
      points.partition { |p| p[0].between?(box[0] - edge, box[2] + edge) && p[1].between?(box[1] - edge, box[3] + edge) }
    end

    # Keeps the points that shape the ground most: the outermost ones and an even
    # spread, and then those where the ground is furthest off. Returns
    # [points, largest and average difference at the points left out].
    def thin(points, limit)
      return [points, nil, nil] if points.size <= limit
      keep = spread(points, limit / 2)
      edge = hull(points)
      every = (edge.size / (limit / 6.0)).ceil # not too many of a straight edge
      edge.each_slice([every, 1].max) { |some| keep[some[0]] = true }
      corners(points, edge).each { |i| keep[i] = true }
      passes = limit > 5_000 ? 3 : 4
      passes.times do |k|
        room = limit - keep.size
        break if room <= 0
        worst_first(points, keep).first((room / (passes - k).to_f).ceil).each { |i, _| keep[i] = true }
      end
      off = differences(points, keep).values.map(&:first)
      [points.each_index.select { |i| keep[i] }.map { |i| points[i] }, off.max || 0.0, off.empty? ? 0.0 : off.inject(:+) / off.size]
    end

    # The point nearest to the middle of each cell of a grid.
    def spread(points, count)
      box = Earth.box(points)
      size = Math.sqrt([(box[2] - box[0]) * (box[3] - box[1]), 1e-6].max / count)
      best = {}
      points.each_with_index do |p, i|
        cx = ((p[0] - box[0]) / size).floor
        cy = ((p[1] - box[1]) / size).floor
        d = (p[0] - box[0] - (cx + 0.5) * size)**2 + (p[1] - box[1] - (cy + 0.5) * size)**2
        best[[cx, cy]] = [d, i] if best[[cx, cy]].nil? || d < best[[cx, cy]][0]
      end
      best.values.map(&:last).each_with_object({}) { |i, keep| keep[i] = true }
    end

    # Positions of the outermost points, with those along straight edges.
    def hull(points)
      order = points.each_index.sort_by { |i| [points[i][0], points[i][1]] }
      half = lambda do |list|
        list.each_with_object([]) do |i, out|
          out.pop while out.size > 1 && Earth.plan_area(points[out[-2]], points[out[-1]], points[i]) < -1e-6
          out << i
        end
      end
      half.call(order) | half.call(order.reverse)
    end

    # Those of the edge where it turns.
    def corners(points, edge)
      edge.each_index.select do |k|
        a, b, c = [edge[k - 1], edge[k], edge[(k + 1) % edge.size]].map { |i| points[i] }
        Earth.plan_area(a, b, c).abs > 1e-3 * Math.hypot(c[0] - a[0], c[1] - a[1])
      end.map { |k| edge[k] }
    end

    # For each triangle the point furthest off, and some more if it covers many.
    # The furthest off come first.
    def worst_first(points, keep)
      differences(points, keep).map { |i, (off, t)| [i, off, t] }.group_by(&:last)
                               .flat_map { |_, list| ([list.max_by { |row| row[1] }] + list.each_slice(12).map(&:first).drop(1)).uniq }
                               .sort_by { |row| -row[1] }
    end

    # { position => [height difference, triangle] } of the points left out.
    def differences(points, keep)
      base = keep.keys.map { |i| points[i] }
      triangles = Tin.triangulate(base.map { |p| [p[0], p[1]] })
      grid = Earth::Grid.new(base, triangles)
      planes = {}
      points.each_index.reject { |i| keep[i] }.each_with_object({}) do |i, found|
        p = points[i]
        t = grid.near([p[0], p[1], p[0], p[1]]).find { |k| holds?(triangles[k].map { |v| base[v] }, p) }
        next unless t
        planes[t] ||= Earth.plane(*triangles[t].map { |v| base[v] })
        found[i] = [(Earth.height(planes[t], p) - p[2]).abs, t]
      end
    end

    def holds?(corners, p, slack = 1e-9)
      a, b, c = corners
      [[a, b], [b, c], [c, a]].all? { |u, v| Earth.plan_area(u, v, p) >= -slack }
    end
  end
end
