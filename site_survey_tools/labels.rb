# encoding: UTF-8
# frozen_string_literal: true

# Coordinate labels: a point's northing, easting and elevation written in the
# model. How a label looks is set by its type; changing a type changes every
# label that uses it. Types are stored in the model.
require 'json'

module SiteSurveyTools
  module Labels
    KIND = 'coordinate_label'
    STANDARD = 'Standard'
    DEFAULTS = {
      'style' => 'screen',       # screen (a text of SketchUp, one size at any zoom) or flat (on the ground)
      'order' => 'NE',           # NE or EN
      'coordinates' => true, 'elevation' => false,
      'stacked' => true,         # one value per line
      'north_prefix' => 'N ', 'east_prefix' => 'E ', 'elev_prefix' => 'EL ', 'suffix' => '',
      'units' => 'm', 'decimals' => 3, 'grouping' => false,
      'size' => 2.0,             # height of capitals on paper, mm
      'scale' => 100.0,          # of the drawing, 1: (flat style)
      'font' => 'Arial', 'bold' => false, 'color' => '#1e1e1e',
      'marker' => 'cross',       # cross, dot, arrow or none
      'leader' => true
    }.freeze
    CHOICES = { 'style' => %w[flat screen], 'order' => %w[NE EN], 'units' => %w[m mm ft usft],
                'marker' => %w[cross dot arrow none] }.freeze
    CAPITALS = 0.716 # of the point size: Arial, and close to it for most fonts
    LIFT = 0.01 # metres above the point, so labels do not flicker on faces

    module_function

    # --- types -----------------------------------------------------------------

    # { name => properties }. Properties added in later versions get defaults.
    def types
      stored = begin
        JSON.parse(Builder.model.get_attribute(Builder::DICT, 'label_types') || '{}')
      rescue JSON::ParserError # damaged: go on with the standard one
        {}
      end
      stored = { STANDARD => {} } unless stored.is_a?(Hash) && !stored.empty?
      stored.each_with_object({}) { |(name, props), all| all[name] = DEFAULTS.merge(modern(props)) }
    end

    # As the panel shows them: once the model has a drawing scale, that one counts.
    def shown_types
      return types unless Looks.scale_set?
      types.map { |name, props| [name, props.merge('scale' => Looks.drawing_scale)] }.to_h
    end

    # The style of a label; one that is not in the list any more is drawn like the first.
    def type_of(group, known = types)
      name = group.get_attribute(Builder::DICT, 'type')
      known.key?(name) ? name : known.keys.first
    end

    # For the panel: how many labels use each style, and the styles of the selected ones.
    def state(picked)
      known = types
      count = all.each_with_object(Hash.new(0)) { |g, n| n[type_of(g, known)] += 1 }
      { 'names' => known.keys, 'count' => count, 'picked' => picked.select { |g| label?(g) }.map { |g| type_of(g, known) }.uniq, 'used' => current }
    end

    # Up to version 3.7.2 the height was in metres of the model.
    def modern(props)
      return props if props['scale'] || !props['height']
      props.reject { |key, _| key == 'height' }.merge('scale' => props['height'] * 1000.0 / DEFAULTS['size'])
    end

    # Whether texts of SketchUp take a font from Ruby (2026.2 and newer).
    def fonts?
      Sketchup::Text.method_defined?(:font=)
    end

    # The font size that gives capitals this high on paper.
    def points(size)
      [(size / 25.4 * 72 / CAPITALS).round, 1].max
    end

    def current
      name = Builder.model.get_attribute(Builder::DICT, 'label_type')
      types.key?(name) ? name : types.keys.first
    end

    def store(all, current_name)
      Builder.model.set_attribute(Builder::DICT, 'label_types', JSON.generate(all))
      Builder.model.set_attribute(Builder::DICT, 'label_type', current_name)
    end

    # Checks the values from the form and returns a full set of properties.
    def check(props)
      out = DEFAULTS.each_with_object({}) do |(key, default), all|
        value = props.key?(key) ? props[key] : default
        all[key] = [true, false].include?(default) ? value == true : value
      end
      CHOICES.each do |key, allowed|
        raise ArgumentError, "Unknown #{key}: #{out[key]}" unless allowed.include?(out[key])
      end
      out['decimals'] = SurveyMath.field(out['decimals'], 'Decimals', 3).to_i
      raise ArgumentError, 'Decimals must be 0 to 6' unless (0..6).cover?(out['decimals'])
      { 'size' => 'Text height', 'scale' => 'Drawing scale' }.each do |key, title|
        out[key] = SurveyMath.field(out[key], title, DEFAULTS[key])
        raise ArgumentError, "#{title} must be more than 0" unless out[key] > 0
      end
      raise ArgumentError, 'Text height must be 100 mm or less: it is the height on paper' if out['size'] > 100
      raise ArgumentError, 'Choose a text colour' unless out['color'] =~ /\A#\h{6}\z/
      out['font'] = 'Arial' if out['font'].to_s.strip.empty?
      unless out['coordinates'] || out['elevation']
        raise ArgumentError, 'Show the coordinates, the elevation, or both'
      end
      out
    end

    # --- text ------------------------------------------------------------------

    def format_value(metres, props)
      value = metres / SurveyMath.unit_factor(props['units'])
      text = format("%.#{props['decimals']}f", value)
      text = text.sub(/\A-(?=[0.]*\z)/, '') # no "-0.000"
      return text unless props['grouping']
      whole, fraction = text.split('.')
      whole = whole.gsub(/(\d)(?=(\d{3})+\z)/, '\1,')
      fraction ? "#{whole}.#{fraction}" : whole
    end

    # point: survey [e, n, z] in metres.
    def text(point, props)
      write = ->(prefix, value) { "#{props[prefix]}#{format_value(value, props)}#{props['suffix']}" }
      values = []
      if props['coordinates']
        values = [write.call('north_prefix', point[1]), write.call('east_prefix', point[0])]
        values.reverse! if props['order'] == 'EN'
      end
      values << write.call('elev_prefix', point[2]) if props['elevation']
      values.join(props['stacked'] ? "\n" : '  ')
    end

    # --- labels in the model -----------------------------------------------------

    # All labels. They sit at the top level of the model, never inside a group.
    def all
      Builder.model.entities.grep(Sketchup::Group).select { |g| label?(g) }
    end

    def label?(entity)
      entity.is_a?(Sketchup::Group) && entity.get_attribute(Builder::DICT, 'kind') == KIND
    end

    # link: what the label points at, see Attach.
    def add(point, text_at, type = current, link = nil)
      group = Builder.model.entities.add_group
      group.name = 'Coordinate Label'
      group.layer = Builder.tag('Survey - Coordinates', [30, 30, 30])
      group.set_attribute(Builder::DICT, 'kind', KIND)
      group.set_attribute(Builder::DICT, 'type', type)
      keep_points(group, point, text_at)
      keep_place(group, link)
      draw(group)
    end

    # Both points as seen from inside the group.
    def keep_points(group, point, text_at)
      group.set_attribute(Builder::DICT, 'at', JSON.generate([point, text_at].map { |p| [p.x.to_f, p.y.to_f, p.z.to_f] }))
    end

    def points_of(group)
      JSON.parse(group.get_attribute(Builder::DICT, 'at')).map { |p| Geom::Point3d.new(*p) }
    end

    # Remembers where the label is and what it points at.
    def keep_place(group, link)
      kept = { 'id' => group.persistent_id, 'at' => group.transformation.to_a }
      group.set_attribute(Builder::DICT, 'place', JSON.generate(kept.merge(link || {})))
    end

    def place_of(group)
      text = group.get_attribute(Builder::DICT, 'place')
      text && JSON.parse(text)
    end

    # --- moving labels -------------------------------------------------------------

    # A label works like a text of SketchUp: moving it moves the words, and its arrow
    # stays on the point. The point moves only with the element it is on. A copy is
    # another label, for the point where it was put.
    # Returns what is to be done as something to call, or nil.
    def job_for(group, everyone = [group])
      was = place_of(group)
      return first_job(group, everyone) unless was
      return -> { settle(group) } if was['id'] != group.persistent_id
      point, text_at = world_points(group, was['at'])
      host = Attach.host_of(was)
      now = Attach.spot(was['to'])
      own = step(was['at'], group)
      by = host && step(was['on']['place'], host)
      by ||= slide(point, now) if now && !Attach.close?(point, now)
      loose = host.nil? && now.nil?
      by = own if loose && moved_with_others?
      return loose && (was['to'] || was['on']) ? attach_job(group, point) : nil unless own || by
      lambda do
        to = now || (by ? point.transform(by) : point)
        link = loose ? Attach.from_point(to) : renewed(was, host)
        catch_up(group, to, text_at.transform(own || by), link)
      end
    end

    # Labels of version 3.7.1 and older did not remember their place.
    def first_job(group, everyone)
      still = Geom::Transformation.new.to_a
      own = step(still, group)
      point, text_at = world_points(group, still)
      return attach_job(group, point) unless own
      at = group.get_attribute(Builder::DICT, 'at')
      copy = everyone.any? { |g| g != group && g.get_attribute(Builder::DICT, 'at') == at }
      return -> { settle(group) } if copy || moved_with_others? || !Builder.model.selection.include?(group)
      -> { catch_up(group, point, text_at.transform(own), Attach.from_point(point)) }
    end

    # The element may have been drawn anew, or the label may be of an older version.
    def attach_job(group, point)
      link = Attach.from_point(point)
      # Looked for once, and again with Update all: looking takes time.
      -> { keep_place(group, link) }
    end

    def renewed(was, host)
      { 'to' => was['to'], 'on' => host && was['on'].merge('place' => host.transformation.to_a) }
    end

    def world_points(group, place = group.transformation.to_a)
      frame = Geom::Transformation.new(place)
      points_of(group).map { |p| p.transform(frame) }
    end

    # The move since a place, or nil if there was none.
    def step(place, entity)
      now = entity.transformation
      return nil if now.to_a.zip(place).all? { |a, b| (a - b).abs < 1e-6 }
      now * Geom::Transformation.new(place).inverse
    end

    def slide(from, to)
      Geom::Transformation.translation(Geom::Vector3d.new(*Attach.arrow(from, to)))
    end

    # Together with something else, the whole label moves.
    def moved_with_others?
      Builder.model.selection.any? { |e| !label?(e) }
    end

    # Takes the label as it stands now.
    def settle(group)
      keep_place(group, Attach.from_point(world_points(group)[0]))
      draw(group)
    end

    # point and text_at as they should be in the model.
    def catch_up(group, point, text_at, link)
      back = group.transformation.inverse
      keep_points(group, point.transform(back), text_at.transform(back))
      keep_place(group, link)
      draw(group)
    end

    # Ground was drawn anew: labels on its surface go up or down with it.
    def on_ground(ground, data)
      safely { lift(ground, data) } unless Builder.model.active_path
    end

    def lift(ground, data)
      mine = all.select do |group|
        on = (safely { place_of(group) } || {})['on']
        on && on['ground'] && on['pid'] == ground.persistent_id
      end
      return if mine.empty?
      mine.each do |group|
        job = job_for(group)
        job.call if job
      end
      places = mine.map { |group| world_points(group) }
      mine.zip(places, Attach.surface(ground, data, places.map(&:first))).each do |group, (point, text_at), now|
        next if now.nil? || Attach.close?(point, now)
        catch_up(group, now, text_at.transform(slide(point, now)), renewed(place_of(group), ground))
      end
    end

    # Brings every label up to date and tries to attach loose ones. Returns those that
    # are still on nothing.
    def update_all
      labels = all
      unless Builder.model.active_path
        labels.each { |group| safely { put_right(group, labels) } }
      end
      refresh(labels)
      labels.reject { |g| safely { attached?(g) } }
    end

    def put_right(group, labels)
      job = job_for(group, labels)
      job.call if job
      return if attached?(group)
      link = Attach.from_point(world_points(group)[0])
      keep_place(group, link) if link
    end

    NEAR = 90 # pixels on the screen

    # Puts the text of labels next to their points, as seen now: in the direction it has
    # on the screen, but not further away. Returns how many changed.
    def bring_near(view, labels)
      labels.count { |group| safely { near(view, group) } }
    end

    def near(view, group)
      point, text_at = world_points(group)
      a, b = [point, text_at].map { |p| view.screen_coords(p) }
      x = b.x.to_f - a.x.to_f
      y = b.y.to_f - a.y.to_f
      long = Math.hypot(x, y)
      x, y, long = NEAR * 0.7, -NEAR * 0.7, NEAR if long < 1
      share = [NEAR / long, 1.0].min
      now = Tools.facing(view, point, a.x.to_f + x * share, a.y.to_f + y * share)
      return false if now.nil? || now.distance(text_at).to_f < 0.1
      was = place_of(group)
      now = Geom::Point3d.new(now.x, now.y, point.z) if types[type_of(group)]['style'] == 'flat'
      catch_up(group, point, now, was && { 'to' => was['to'], 'on' => was['on'] })
      true
    end

    def attached?(group)
      was = place_of(group)
      was && (Attach.host_of(was) || Attach.spot(was['to'])) ? true : false
    end

    # Redraws labels with the coordinates of where they are now.
    def refresh(labels = all)
      known = types
      labels.count { |g| safely { draw(g, known) } }
    end

    # One damaged label must not hold up the others, nor the ground.
    def safely
      yield
    rescue StandardError => e
      puts "SiteSurveyTools: label: #{e.class}: #{e.message}" if Dialog.debug
      nil
    end

    def draw(group, known = types)
      props = known[group.get_attribute(Builder::DICT, 'type')] || known.values.first
      point, text_at = points_of(group)
      words = text(Builder.to_survey(point.transform(group.transformation)), props)
      ents = Builder.empty(group)
      if props['style'] == 'screen'
        draw_screen(ents, words, point, text_at, props)
      else
        Scales.each(ents, true) { |part| draw_flat(part, words, point, text_at, props) }
      end
      group
    end

    def draw_screen(ents, words, point, text_at, props)
      vector = Geom::Vector3d.new(text_at.x - point.x, text_at.y - point.y, text_at.z - point.z)
      note = ents.add_text(words, point, vector)
      note.font = { name: props['font'], size: points(props['size']), bold: props['bold'] } if fonts?
      note.leader_type = ALeaderModel # the text keeps its place in the model
      note.material = color(props)
      note.arrow_type = {
        'cross' => Sketchup::Dimension::ARROW_SLASH, 'dot' => Sketchup::Dimension::ARROW_DOT,
        'arrow' => Sketchup::Dimension::ARROW_CLOSED, 'none' => Sketchup::Dimension::ARROW_NONE
      }[props['marker']]
      note.display_leader = props['leader']
    end

    def draw_flat(ents, words, point, text_at, props)
      size = props['size'] * Looks.drawing_scale('paper_scale' => props['scale']) / 1000.0 * Builder::M
      lift = LIFT * Builder::M
      z = text_at.z + lift
      at = ->(x, y) { Geom::Point3d.new(x, y, point.z + lift) }
      side = text_at.x >= point.x ? 1.0 : -1.0
      paint = color(props)

      share = capitals(ents, props['font'], props['bold'])
      letters = ents.add_group
      letters.entities.add_3d_text(words, TextAlignLeft, props['font'], props['bold'], false,
                                   size / share, 0.0, 0.0, true, 0.0)
      # Without its outline small text stays readable.
      letters.entities.grep(Sketchup::Edge).each { |edge| edge.hidden = true }
      letters.material = paint
      box = letters.bounds
      near = side > 0 ? box.min.x : box.max.x
      shift = Geom::Vector3d.new(text_at.x + side * size * 1.3 - near, text_at.y - box.center.y, z - box.min.z)
      letters.transform!(Geom::Transformation.translation(shift))

      lines = []
      if props['leader']
        bend = Geom::Point3d.new(text_at.x, text_at.y, z)
        lines << [at.call(point.x, point.y), bend]
        lines << [bend, Geom::Point3d.new(text_at.x + side * size, text_at.y, z)]
      end
      lines.each { |a, b| paint_edge(ents.add_line(a, b), paint) }
      draw_marker(ents.add_group, props['marker'], point, text_at, at, size, paint) unless props['marker'] == 'none'
    end

    # How high capitals of a font really come out, for a height of 1.
    def capitals(ents, font, bold)
      (@capitals ||= {})[[font, bold]] ||= begin
        trial = ents.add_group
        trial.entities.add_3d_text('H', TextAlignLeft, font, bold, false, 100.0, 0.0, 0.0, true, 0.0)
        heights = trial.entities.grep(Sketchup::Edge).flat_map(&:vertices).map { |v| v.position.y.to_f }
        trial.erase!
        high = heights.empty? ? 0.0 : (heights.max - heights.min) / 100.0
        high.between?(0.3, 3.0) ? high : 1.0
      end
    end

    def paint_edge(edge, paint)
      edge.material = paint if edge
    end

    def draw_marker(group, kind, point, text_at, at, size, paint)
      ents = group.entities
      x = point.x
      y = point.y
      case kind
      when 'cross'
        r = size * 0.5
        paint_edge(ents.add_line(at.call(x - r, y), at.call(x + r, y)), paint)
        paint_edge(ents.add_line(at.call(x, y - r), at.call(x, y + r)), paint)
      when 'dot'
        r = size * 0.2
        ents.add_face((0...16).map { |i| at.call(x + r * Math.cos(i * Math::PI / 8), y + r * Math.sin(i * Math::PI / 8)) })
      else
        turn = Math.atan2(text_at.y - y, text_at.x - x)
        wings = [turn + 0.25, turn - 0.25].map { |a| at.call(x + size * 0.8 * Math.cos(a), y + size * 0.8 * Math.sin(a)) }
        ents.add_face([at.call(x, y)] + wings)
      end
      group.material = paint
    end

    def color(props)
      hex = props['color'].downcase
      Builder.material("Survey #{hex}", hex.scan(/\h\h/).map { |c| c.to_i(16) })
    end
  end
end
