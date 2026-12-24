# encoding: UTF-8
# frozen_string_literal: true

require 'json'

module SiteSurveyTools
  # How property lines, lots and contours are drawn: colours, line types, tags and
  # text. The model remembers a look for new ones, and each line has its own.
  module Looks
    DEFAULTS = {
      'line_color' => '#c81e1e', 'line_type' => 'Solid Basic', 'line_tag' => 'Survey - Property Line', 'marks' => true, 'face' => false,
      'text' => true, 'font' => 'Arial', 'bold' => false, 'text_color' => '#1e1e1e', 'text_height' => '',
      'corner_height' => '', 'area_height' => '', 'fit' => false,
      'text_tag' => 'Survey - Labels', 'bearings' => true, 'corners' => true, 'lot_corners' => false, 'caption' => '', 'area' => true, 'area_as' => 'auto',
      'minor_color' => '#785a32', 'major_color' => '#3c230a', 'contour_type' => 'Solid Basic',
      'contour_tag' => 'Survey - Contours', 'contour_text' => true
    }.freeze
    COLORS = %w[line_color text_color minor_color major_color].freeze
    TAGS = %w[line_tag text_tag contour_tag].freeze
    TYPES = %w[line_type contour_type].freeze
    TAG_COLORS = { 'line_tag' => [200, 30, 30], 'text_tag' => [30, 30, 30], 'contour_tag' => [120, 80, 30] }.freeze
    # Which settings belong to each half of the panel.
    CONTOUR = %w[minor_color major_color contour_type contour_tag contour_text].freeze

    module_function

    def model
      Sketchup.active_model
    end

    # --- named styles ----------------------------------------------------------------
    #
    # Lines and contours each have a list: { name => settings }. The model keeps
    # its own, and this computer keeps a copy for other models.

    STANDARD = 'Standard'
    PARTS = %w[lines contours].freeze

    def keys_of(part)
      part == 'contours' ? CONTOUR : DEFAULTS.keys - CONTOUR
    end

    def standard(part)
      DEFAULTS.select { |k, _| keys_of(part).include?(k) }
    end

    def styles(part)
      saved = JSON.parse(model.get_attribute(Builder::DICT, 'styles') || '{}')[part] || {}
      known = { STANDARD => {} }.merge(library[part] || {}).merge(saved)
      known.map { |name, look| [name, standard(part).merge(look)] }.to_h
    end

    # Name of the style for new lines.
    def in_use(part)
      name = JSON.parse(model.get_attribute(Builder::DICT, 'styles_used') || '{}')[part]
      styles(part).key?(name) ? name : STANDARD
    end

    def use(part, name)
      used = PARTS.map { |x| [x, in_use(x)] }.to_h.merge(part => name)
      model.set_attribute(Builder::DICT, 'styles_used', JSON.generate(used))
    end

    def keep(part, list)
      all = JSON.parse(model.get_attribute(Builder::DICT, 'styles') || '{}').merge(part => list)
      model.set_attribute(Builder::DICT, 'styles', JSON.generate(all))
    end

    # Encoded, because the registry on Windows does not take every character.
    def library
      text = Sketchup.read_default('SiteSurveyTools', 'styles')
      text.to_s.empty? ? {} : JSON.parse(text.unpack1('m0').force_encoding('UTF-8'))
    rescue ArgumentError, JSON::ParserError # damaged: go without
      {}
    end

    def keep_on_computer(part, list)
      text = [JSON.generate(library.merge(part => list))].pack('m0')
      Sketchup.write_default('SiteSurveyTools', 'styles', text)
    end

    # The look for new lines in this model.
    def current
      PARTS.inject({}) do |look, part|
        name = in_use(part)
        look.merge(styles(part)[name]).merge("#{part}_style" => name)
      end
    end

    def stored(entity)
      text = entity.get_attribute(Builder::DICT, 'look')
      text ? DEFAULTS.merge(JSON.parse(text)) : DEFAULTS.dup
    end

    # Lines, or contours, in the model that use a style.
    def users(part, name)
      targets(part, 'all').select { |g| of(g)["#{part}_style"] == name }
    end

    def style_name(name)
      name = name.to_s.strip
      raise ArgumentError, 'Enter a name for the style' if name.empty?
      raise ArgumentError, 'That name is too long' if name.size > 60
      name
    end

    # The look an existing line, lot or ground was drawn with.
    def of(entity)
      return stored(entity) if entity.get_attribute(Builder::DICT, 'look')
      DEFAULTS.merge('lines_style' => STANDARD, 'contours_style' => STANDARD) # made before there were styles
    end

    def store(entity, look)
      entity.set_attribute(Builder::DICT, 'look', JSON.generate(look))
    end

    # Checks what was typed.
    def clean(values)
      look = DEFAULTS.merge(values.select { |k, _| DEFAULTS.key?(k) })
      COLORS.each { |k| raise ArgumentError, "Not a colour: #{look[k]}" unless look[k] =~ /\A#\h{6}\z/ }
      TAGS.each do |k|
        look[k] = look[k].to_s.strip
        raise ArgumentError, 'Enter a tag name' if look[k].empty?
      end
      raise ArgumentError, 'Enter a font name' if look['font'].to_s.strip.empty?
      %w[text_height corner_height area_height].each do |k|
        raise ArgumentError, 'Text height cannot be negative' if SurveyMath.field(look[k], 'Text height', 0.0) < 0
      end
      look
    end

    # --- using a look --------------------------------------------------------------

    def rgb(hex)
      hex[1..-1].scan(/../).map { |c| c.to_i(16) }
    end

    def paint(hex)
      Builder.material("Survey #{hex}", rgb(hex))
    end

    # The tag named under key, with its line type.
    def tag(look, key, type_key = nil)
      name = look[key]
      return model.layers[0] if name == 'Untagged'
      layer = Builder.tag(name, TAG_COLORS[key])
      set_type(layer, look[type_key]) if type_key
      layer
    end

    # Line types belong to tags, since SketchUp 2019. Older versions go without.
    # rubocop:disable SketchupSuggestions/Compatibility
    def types
      model.respond_to?(:line_styles) ? model.line_styles.names : []
    end

    def set_type(layer, name)
      return unless layer.respond_to?(:line_style=) && types.include?(name)
      now = layer.line_style ? layer.line_style.name : 'Solid Basic'
      layer.line_style = model.line_styles[name] unless now == name
    end

    # rubocop:enable SketchupSuggestions/Compatibility

    # Dashes only show on edges that are on the tag themselves.
    def dashed?(look, key)
      look[key] != 'Solid Basic' && types.include?(look[key])
    end

    # --- changing what is there ------------------------------------------------------

    def line?(entity)
      entity.is_a?(Sketchup::Group) && entity.get_attribute(Builder::DICT, 'kind') == 'property_line'
    end

    # The contours of a selected toposolid, or the contours themselves.
    def contours(entity)
      return nil unless entity.is_a?(Sketchup::Group)
      return entity if entity.get_attribute(Builder::DICT, 'owner_pid')
      entity.get_attribute(Builder::DICT, 'kind') == 'toposolid' ? Builder.contours_of(entity) : nil
    end

    # What a scope covers: 'selected', 'tag' (with its name) or 'all'.
    # part: 'lines' or 'contours'.
    def targets(part, scope, tag_name = nil)
      list = with_lots(scope == 'selected' ? model.selection.to_a : model.active_entities.to_a)
      found = part == 'contours' ? list.map { |e| contours(e) }.compact.uniq : list.select { |e| line?(e) }
      found = found.select { |e| tag_title(e.layer) == tag_name } if scope == 'tag'
      found
    end

    # Also what is inside the groups of subdivisions.
    def with_lots(list)
      list.flat_map { |e| Builder.subdivision_box(e) ? with_lots(e.entities.to_a) : [e] }
    end

    def tag_title(layer)
      layer.nil? || layer == model.layers[0] ? 'Untagged' : layer.name
    end

    def tags
      names = model.layers.map { |l| tag_title(l) }
      (['Untagged'] + names.sort).uniq
    end

    # Draws a property line or lot again with another look. Its place, size and
    # data stay.
    def redraw_line(group, look)
      data = JSON.parse(group.get_attribute(Builder::DICT, 'boundary'))
      corners = data['points'].map { |p| Builder.to_survey(Geom::Point3d.new(*p)) }
      lot = !Builder.lot_data(group).nil?
      # Lines from a monument are kept as they are.
      ties = group.entities.grep(Sketchup::ConstructionLine).map { |c| [c.start, c.end] }.select(&:all?)
      Builder.property_line(
        { 'points' => corners.map { |p| p[0, 2] }, 'bulges' => data['bulges'], 'tie' => [], 'in_place' => true,
          'closed' => group.get_attribute(Builder::DICT, 'closed') },
        { 'group' => group, 'name' => group.name, 'elevation' => corners.first[2], 'look' => look, 'retag' => true,
          'labels_inside' => lot, 'title' => lot ? group.name.upcase : nil }
      )
      ties.each do |a, b|
        line = group.entities.add_cline(a, b)
        line.stipple = '-.-' if line
      end
    end

    def restyle_contours(group, look)
      group.make_unique # see Builder.empty
      group.layer = tag(look, 'contour_tag', 'contour_type')
      store(group, look)
      owner = model.find_entity_by_persistent_id(group.get_attribute(Builder::DICT, 'owner_pid'))
      store(owner, look) if owner && owner.valid?
      group.entities.grep(Sketchup::Group).each { |line| paint_contour(line, look) }
    end

    # One contour line: a group with edges and, on major ones, an elevation.
    def paint_contour(line, look, major = nil)
      line.make_unique
      texts = line.entities.grep(Sketchup::Text)
      major = !texts.empty? if major.nil?
      colour = paint(look[major ? 'major_color' : 'minor_color'])
      layer = dashed?(look, 'contour_type') ? tag(look, 'contour_tag') : model.layers[0]
      line.entities.grep(Sketchup::Edge).each do |edge|
        edge.material = colour
        edge.layer = layer
      end
      texts.each do |text|
        text.material = colour
        text.hidden = look['contour_text'] == false
      end
    end

    COMMON_FONTS = ['Arial', 'Arial Narrow', 'Calibri', 'Courier New', 'Tahoma', 'Times New Roman', 'Verdana'].freeze

    # Names of the fonts on this computer; on a Mac, a few that are always there.
    def fonts
      @fonts ||= (COMMON_FONTS + installed_fonts).uniq.sort_by(&:downcase)
    end

    def installed_fonts
      return [] unless Sketchup.platform == :platform_win
      require 'win32/registry'
      names = []
      [Win32::Registry::HKEY_LOCAL_MACHINE, Win32::Registry::HKEY_CURRENT_USER].each do |root|
        begin
          root.open('SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion\\Fonts') { |list| list.each_value { |name, _, _| names << name } }
        rescue StandardError # not there, or a name Ruby cannot read: keep what there is
          next
        end
      end
      font_families(names)
    rescue LoadError
      []
    end

    # "Tahoma Bold (TrueType)" => "Tahoma". Bold has a box of its own.
    def font_families(names)
      names.flat_map { |n| n.encode('UTF-8', invalid: :replace, undef: :replace, replace: '').sub(/\s*\([^)]*\)\s*\z/, '').split(/\s+&\s+/) }
           .map { |n| n.sub(/(\s+(Bold|Italic|Oblique|Regular))+\z/i, '').strip }
           .reject { |n| n.empty? || n =~ /[-_]|\d,\d/ }.uniq
    end

    # Colours of the materials in the model, to choose from.
    def model_colors
      model.materials.map { |m| hex(m.color) }.uniq.first(36)
    end

    def hex(color)
      format('#%02x%02x%02x', color.red, color.green, color.blue)
    end

    # Whether the style of the model shows the colours of edges at all.
    def colors_shown?
      model.rendering_options['EdgeColorMode'] == 0
    end

    def show_colors
      model.rendering_options['EdgeColorMode'] = 0
    end
  end
end
