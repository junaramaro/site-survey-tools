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
      'style' => 'flat',         # flat (3D text lying on the ground) or screen (faces the viewer)
      'order' => 'NE',           # NE or EN
      'coordinates' => true, 'elevation' => false,
      'stacked' => true,         # one value per line
      'north_prefix' => 'N ', 'east_prefix' => 'E ', 'elev_prefix' => 'EL ', 'suffix' => '',
      'units' => 'm', 'decimals' => 3, 'grouping' => false,
      'height' => 0.5,           # text height, metres (flat style)
      'font' => 'Arial', 'bold' => false, 'color' => '#1e1e1e',
      'marker' => 'cross',       # cross, dot, arrow or none
      'leader' => true
    }.freeze
    CHOICES = { 'style' => %w[flat screen], 'order' => %w[NE EN], 'units' => %w[m mm ft usft],
                'marker' => %w[cross dot arrow none] }.freeze
    LIFT = 0.01 # metres above the point, so labels do not flicker on faces

    module_function

    # --- types -----------------------------------------------------------------

    # { name => properties }. Properties added in later versions get defaults.
    def types
      text = Builder.model.get_attribute(Builder::DICT, 'label_types')
      stored = text ? JSON.parse(text) : { STANDARD => {} }
      stored.each_with_object({}) { |(name, props), all| all[name] = DEFAULTS.merge(props) }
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
      out['height'] = SurveyMath.field(out['height'], 'Text height', DEFAULTS['height'])
      raise ArgumentError, 'Text height must be more than 0' unless out['height'] > 0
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

    def add(point, text_at, type = current)
      group = Builder.model.entities.add_group
      group.name = 'Coordinate Label'
      group.layer = Builder.tag('Survey - Coordinates', [30, 30, 30])
      group.set_attribute(Builder::DICT, 'kind', KIND)
      group.set_attribute(Builder::DICT, 'type', type)
      group.set_attribute(Builder::DICT, 'at', JSON.generate([point, text_at].map { |p| [p.x.to_f, p.y.to_f, p.z.to_f] }))
      draw(group)
    end

    # Redraws labels with the coordinates of where they are now.
    def refresh(labels = all)
      known = types
      labels.each { |g| draw(g, known) }
      labels.size
    end

    def draw(group, known = types)
      props = known[group.get_attribute(Builder::DICT, 'type')] || known.values.first
      point, text_at = JSON.parse(group.get_attribute(Builder::DICT, 'at')).map { |p| Geom::Point3d.new(*p) }
      # The label may have been moved with the Move tool since it was made.
      words = text(Builder.to_survey(point.transform(group.transformation)), props)
      ents = Builder.empty(group)
      props['style'] == 'screen' ? draw_screen(ents, words, point, text_at, props) : draw_flat(ents, words, point, text_at, props)
      group
    end

    def draw_screen(ents, words, point, text_at, props)
      vector = Geom::Vector3d.new(text_at.x - point.x, text_at.y - point.y, text_at.z - point.z)
      note = ents.add_text(words, point, vector)
      note.material = color(props)
      note.arrow_type = {
        'cross' => Sketchup::Dimension::ARROW_SLASH, 'dot' => Sketchup::Dimension::ARROW_DOT,
        'arrow' => Sketchup::Dimension::ARROW_CLOSED, 'none' => Sketchup::Dimension::ARROW_NONE
      }[props['marker']]
      note.display_leader = props['leader']
    end

    def draw_flat(ents, words, point, text_at, props)
      size = props['height'] * Builder::M
      z = point.z + LIFT * Builder::M
      at = ->(x, y) { Geom::Point3d.new(x, y, z) }
      side = text_at.x >= point.x ? 1.0 : -1.0
      paint = color(props)

      letters = ents.add_group
      letters.entities.add_3d_text(words, TextAlignLeft, props['font'], props['bold'], false,
                                   size, 0.0, 0.0, true, 0.0)
      # Without its outline small text stays readable.
      letters.entities.grep(Sketchup::Edge).each { |edge| edge.hidden = true }
      letters.material = paint
      box = letters.bounds
      near = side > 0 ? box.min.x : box.max.x
      shift = Geom::Vector3d.new(text_at.x + side * size * 1.3 - near, text_at.y - box.center.y, z - box.min.z)
      letters.transform!(Geom::Transformation.translation(shift))

      lines = []
      if props['leader']
        lines << [at.call(point.x, point.y), at.call(text_at.x, text_at.y)]
        lines << [at.call(text_at.x, text_at.y), at.call(text_at.x + side * size, text_at.y)]
      end
      lines.each { |a, b| paint_edge(ents.add_line(a, b), paint) }
      draw_marker(ents.add_group, props['marker'], point, text_at, at, size, paint) unless props['marker'] == 'none'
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
