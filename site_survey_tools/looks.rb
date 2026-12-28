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
      'corner_height' => '', 'area_height' => '', 'fit' => false, 'length_units' => true, 'area_units' => true,
      'text_style' => 'auto', 'paper_height' => '2', # see TEXTS
      # The name and the area: 'same' as the bearings, or a text of their own.
      'name_style' => 'same', 'name_paper' => '2', 'name_font' => 'Arial', 'name_bold' => false, 'name_color' => '#1e1e1e',
      # Which way texts run: 'along' their line or 'level'; the name 'level' or along the longest 'side'.
      'bearing_turn' => 'along', 'name_turn' => 'level',
      # Beside which side of the line bearings are: 'auto' is outside a property line and inside a lot.
      'bearing_side' => 'auto',
      'text_tag' => 'Survey - Labels', 'bearings' => true, 'corners' => true, 'lot_corners' => false, 'caption' => '', 'area' => true, 'area_as' => 'auto',
      'minor_color' => '#785a32', 'major_color' => '#3c230a', 'contour_type' => 'Solid Basic',
      'contour_tag' => 'Survey - Contours', 'major_type' => 'Solid Basic', 'major_tag' => 'Survey - Main Contours',
      # Thickness in mm on paper; blank is a line of SketchUp. Elevations on 'main', 'all' or 'none'.
      'minor_width' => '', 'major_width' => '', 'contour_labels' => 'main'
    }.freeze
    # How high a text is. auto: as high as its side or lot allows. paper: in mm on paper, at
    # the drawing scale of the model. flat: in metres of the model. The name can also be a text of SketchUp ('screen'), which has one size at
    # any zoom but is always level, or be the 'same' as the bearings.
    TEXTS = %w[auto paper flat].freeze
    NAMES = (TEXTS + %w[screen same]).freeze
    TURNS = { 'bearing_turn' => %w[along level], 'name_turn' => %w[level side],
              'bearing_side' => %w[auto outside inside] }.freeze
    COLORS = %w[line_color text_color name_color minor_color major_color].freeze
    TAGS = %w[line_tag text_tag contour_tag major_tag].freeze
    TYPES = %w[line_type contour_type major_type].freeze
    TAG_COLORS = { 'line_tag' => [200, 30, 30], 'text_tag' => [30, 30, 30], 'contour_tag' => [120, 80, 30], 'major_tag' => [60, 35, 10] }.freeze
    # Which settings belong to each half of the panel.
    CONTOUR = %w[minor_color major_color contour_type contour_tag major_type major_tag minor_width major_width contour_labels].freeze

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
      known.map { |name, look| [name, standard(part).merge(part == 'lines' ? modern(look) : modern_contours(look))] }.to_h
    end

    # Settings of older versions in the words of this one.
    def modern(look)
      look = look.dup
      own = look.delete('name_own') # a box to tick, in 3.7.3 to 3.7.5
      look['name_style'] = 'same' if own == false
      typed = ->(key) { !look[key].to_s.strip.empty? }
      if look['text_style'] == 'screen' # bearings that did not follow their lines, until 3.7.6
        look['text_style'] = 'paper'
        look = look.merge(name_as_bearings(look)).merge('name_style' => 'screen') if look.fetch('name_style', 'same') == 'same'
      end
      if look.fetch('text_style', 'flat') == 'flat'
        look = look.merge(name_as_bearings(look)).merge('name_style' => 'flat') if typed.call('area_height') && look.fetch('name_style', 'same') == 'same'
        look['text_style'] = typed.call('text_height') ? 'flat' : 'auto'
      end
      look['name_style'] = 'auto' if look['name_style'] == 'flat' && !typed.call('area_height')
      look
    end

    # Until version 4.3 main and sub contours had one line type and tag.
    def modern_contours(look)
      shown = look['contour_text']
      look = look.reject { |k, _| k == 'contour_text' }
      look = look.merge('contour_labels' => shown == false ? 'none' : 'main') unless shown.nil? || look.key?('contour_labels')
      return look if look.key?('major_type') || !look.key?('contour_type')
      look.merge('major_type' => look['contour_type'], 'major_tag' => look['contour_tag'])
    end

    def name_as_bearings(look)
      { 'name_paper' => 'paper_height', 'name_font' => 'font', 'name_bold' => 'bold', 'name_color' => 'text_color' }
        .select { |_, key| look.key?(key) }.map { |name, key| [name, look[key]] }.to_h
    end

    # --- drawing scale ---------------------------------------------------------------

    SCALES = [1, 2, 5, 10, 20, 25, 50, 75, 100, 125, 150, 200, 250, 300, 400, 500, 750, 1000, 1250, 1500, 2000, 2500, 5000, 10_000].freeze

    # One for the whole model, so that all texts fit together. Up to version 3.7.6 every
    # style had its own; that one counts until the scale is set.
    def drawing_scale(look = {})
      @at || base_scale(look)
    end

    # While the block runs, everything is sized for this scale. See Scales.
    def at_scale(scale)
      before = @at
      @at = scale
      yield
    ensure
      @at = before
    end

    # The scale that is drawn for now, when it is not that of the model.
    def other_scale
      @at unless @at.nil? || @at == base_scale
    end

    def base_scale(look = {})
      known = model.get_attribute(Builder::DICT, 'drawing_scale') || SurveyMath.field(look['paper_scale'], 'Drawing scale', 0.0)
      known.to_f > 0 ? known.to_f : suggested_scale
    end

    def scale_set?
      !model.get_attribute(Builder::DICT, 'drawing_scale').nil?
    end

    def drawing_scale=(scale)
      model.set_attribute(Builder::DICT, 'drawing_scale', scale.to_f)
    end

    # Before one was set: that of a style from an older version, or what fits the view.
    def suggested_scale
      old = styles('lines').values.find { |look| on_paper?(look) && look['paper_scale'] }
      return SurveyMath.number(old['paper_scale']).to_f if old
      scale_of_view(model.active_view)[0].to_f
    rescue ArgumentError
      100.0
    end

    # The usual drawing scale closest to how big the model is on the screen now.
    # Text drawn for it looks as big as a text of SketchUp does.
    def scale_of_view(view)
      # 96 to the inch: SketchUp counts the scaling of the screen in already.
      shown = view.pixels_to_model(1000, view.camera.target).to_f * 96.0 / 1000.0
      raise ArgumentError, 'The scale of this view cannot be measured. Zoom to the drawing first.' unless shown > 0 && shown < 1e6
      [SCALES.min_by { |s| (Math.log(s) - Math.log(shown)).abs }, shown]
    end

    # Whether the drawing scale matters to a look; for SketchUp text, to centre it.
    def on_paper?(look)
      look['text_style'] == 'paper' || %w[paper screen].include?(look['name_style'])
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
      text.to_s.empty? ? {} : JSON.parse(text.unpack('m0')[0].force_encoding('UTF-8'))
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
      text ? DEFAULTS.merge(modern_contours(modern(JSON.parse(text)))) : DEFAULTS.dup
    end

    # Lines, or contours, in the model that use a style.
    def users(part, name)
      targets(part, 'all').select { |g| of(g)["#{part}_style"] == name }
    end

    # How many lines, or contours, use each style.
    def counts(part)
      targets(part, 'all').each_with_object(Hash.new(0)) { |g, all| all[of(g)["#{part}_style"].to_s] += 1 }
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

    def check_paper(look)
      { 'text_style' => TEXTS, 'name_style' => NAMES }.merge(TURNS).each do |k, known|
        raise ArgumentError, "Unknown text: #{look[k]}" unless known.include?(look[k])
      end
      raise ArgumentError, 'Enter a font name' if look['name_font'].to_s.strip.empty?
      check_height(look['paper_height'], 'on paper', 100) if look['text_style'] == 'paper'
      check_height(look['name_paper'], 'on paper', 100) if %w[paper screen].include?(look['name_style'])
      check_height(look['text_height'], 'of the bearings in metres, or choose Automatic', 1000) if look['text_style'] == 'flat'
      check_height(look['area_height'], 'of the name in metres, or choose Automatic', 1000) if look['name_style'] == 'flat'
    end

    def check_contours(look)
      raise ArgumentError, "Unknown labels: #{look['contour_labels']}" unless %w[main all none].include?(look['contour_labels'])
      %w[minor_width major_width].each do |k|
        value = SurveyMath.field(look[k], 'Line thickness', 0.0)
        raise ArgumentError, 'Line thickness is in mm on paper: from 0.05 to 10, or blank for a normal line' unless value.zero? || value.between?(0.05, 10)
      end
    end

    def check_height(typed, what, most)
      value = SurveyMath.field(typed, 'Text height', 0.0)
      raise ArgumentError, "Enter a text height #{what}" unless value > 0
      raise ArgumentError, "A text height of #{typed} is too much: #{most} #{most == 100 ? 'mm' : 'm'} at most" if value > most
    end

    # Heights that are not in use are left out, so that they never come back by surprise.
    def tidy(look)
      look = look.merge('text_height' => '', 'corner_height' => '') unless look['text_style'] == 'flat'
      look = look.merge('area_height' => '') unless look['name_style'] == 'flat'
      %w[paper_height name_paper].each { |k| look = look.merge(k => DEFAULTS[k]) if SurveyMath.field(look[k], 'Text height', 0.0) <= 0 }
      look
    end

    # The look for the name and the area.
    def of_name(look)
      return look if look['name_style'] == 'same'
      look.merge('text_style' => look['name_style'], 'paper_height' => look['name_paper'], 'font' => look['name_font'],
                 'text_height' => look['area_height'], 'bold' => look['name_bold'], 'text_color' => look['name_color'])
    end

    # The look with the height of its text in metres of the model; blank for automatic.
    def in_metres(look)
      case look['text_style']
      when 'flat' then look
      when 'paper'
        height = SurveyMath.number(look['paper_height']) * drawing_scale(look) / 1000.0
        look.merge('text_height' => height.to_s, 'corner_height' => '')
      else look.merge('text_height' => '', 'corner_height' => '')
      end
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
      check_paper(look)
      check_contours(look)
      # A line type belongs to a tag, so two line types need two tags.
      look['major_tag'] = "#{look['contour_tag']} Main" if look['major_type'] != look['contour_type'] && look['major_tag'] == look['contour_tag']
      look = tidy(look)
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
      return if now == name || shared?(layer)
      layer.line_style = model.line_styles[name]
    end

    # Whether something that is not ours is on a tag. A line type belongs to the whole
    # tag, so it would change there too. Only asked when a line type is to change.
    def shared?(layer)
      return false if DEFAULTS.values_at(*TAGS).include?(layer.name)
      @shared ||= {}
      return @shared[layer.name] if @shared.key?(layer.name)
      @shared[layer.name] = others.any? { |e| e.layer == layer }
    end

    # Looking through a big model takes time: once in each step is enough.
    def look_again
      @shared = nil
    end

    # Everything in the model that this extension did not draw, once for each definition.
    def others(entities = model.entities, seen = {}, &block)
      return enum_for(:others, entities, seen) unless block
      entities.each do |e|
        next if e.get_attribute(Builder::DICT, 'kind') || e.get_attribute(Builder::DICT, 'owner_pid')
        yield e if e.is_a?(Sketchup::Drawingelement)
        next unless Attach.holder?(e) && !seen[e.definition]
        seen[e.definition] = true
        others(e.definition.entities, seen, &block)
      end
    end

    # Tags whose line type cannot be set, among those of a look.
    def refused_types(look)
      [%w[line_tag line_type], %w[contour_tag contour_type], %w[major_tag major_type]].map do |tag, type|
        layer = look[tag] && model.layers[look[tag]]
        next unless layer && layer.respond_to?(:line_style) && look[tag] != 'Untagged' && types.include?(look[type])
        now = layer.line_style ? layer.line_style.name : 'Solid Basic'
        layer.name if now != look[type] && shared?(layer)
      end.compact.uniq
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
      list = with_lots(scope == 'selected' ? Builder.selected.to_a : model.active_entities.to_a)
      found = part == 'contours' ? list.map { |e| contours(e) }.compact.uniq : list.select { |e| line?(e) }
      found = found.select { |e| ([e] + (part == 'contours' ? e.entities.grep(Sketchup::Group) : [])).any? { |g| tag_title(g.layer) == tag_name } } if scope == 'tag'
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
      names = model.layers.map { |l| tag_title(l) }.reject { |n| n.start_with?(Scales::TAG) }
      (['Untagged'] + names.sort).uniq
    end

    # Draws a property line or lot again with another look. Its place, size and
    # data stay.
    # list: a Texts::List to only find out where its texts are.
    def redraw_line(group, look, list = nil)
      data = JSON.parse(group.get_attribute(Builder::DICT, 'boundary'))
      corners = data['points'].map { |p| Builder.to_survey(Geom::Point3d.new(*p)) }
      place = Builder.world_of(group)
      real, bends = Builder.real_shape(data, place)
      lot = !Builder.lot_data(group).nil?
      # Lines from a monument are kept as they are.
      ties = list ? [] : group.entities.grep(Sketchup::ConstructionLine).map { |c| [c.start, c.end] }.select(&:all?)
      Builder.property_line(
        { 'points' => corners.map { |p| p[0, 2] }, 'bulges' => data['bulges'], 'tie' => [], 'in_place' => true,
          'closed' => group.get_attribute(Builder::DICT, 'closed') },
        { 'group' => group, 'name' => group.name, 'elevation' => corners.first[2], 'look' => look, 'retag' => true,
          'labels_inside' => lot, 'title' => lot ? group.name.upcase : nil, 'real' => { 'points' => real, 'bulges' => bends }, 'turned' => Builder.turn_of(place), 'list' => list }
      )
      return if list
      ties.each do |a, b|
        line = group.entities.add_cline(a, b)
        line.stipple = '-.-' if line
      end
    end

    # Returns the contours, which can be new ones.
    def restyle_contours(group, look)
      old = stored(group)
      owner = model.find_entity_by_persistent_id(group.get_attribute(Builder::DICT, 'owner_pid'))
      owner = nil unless owner && owner.valid?
      store(owner, look) if owner
      # Strips and elevations are made with the lines.
      again = Contours.wide?(old) || Contours.wide?(look) || old['contour_labels'] != look['contour_labels']
      return Builder.redraw_contours(owner) if again && owner && Builder.contours_of(owner) == group
      group.make_unique # see Builder.empty
      group.layer = model.layers[0] # each line has its own tag
      store(group, look)
      group.entities.grep(Sketchup::Group).each { |line| paint_contour(line, look) }
      group
    end

    # One contour line: a group with edges and maybe its elevation.
    def paint_contour(line, look, main = nil)
      line.make_unique
      texts = line.entities.grep(Sketchup::Text)
      main = line.get_attribute(Builder::DICT, 'main') if main.nil?
      main = !texts.empty? if main.nil? # of a version that did not tell
      tag_key, type_key, color = main ? %w[major_tag major_type major_color] : %w[contour_tag contour_type minor_color]
      line.layer = tag(look, tag_key, type_key)
      colour = paint(look[color])
      layer = dashed?(look, type_key) ? line.layer : model.layers[0]
      line.entities.grep(Sketchup::Edge).each do |edge|
        edge.material = colour
        edge.layer = layer
      end
      texts.each { |text| text.material = colour }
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

    ONE_COLOR = 1

    # The setting is one for all edges of the model, not only for ours.
    def show_colors(on = true)
      model.rendering_options['EdgeColorMode'] = on ? 0 : ONE_COLOR
    end

    # How many other things show a colour of their own on their edges then: painted
    # edges, and painted groups or components, whose edges take their colour.
    def painted_others
      edges = 0
      objects = 0
      others.each do |e|
        next unless e.material
        edges += 1 if e.is_a?(Sketchup::Edge)
        objects += 1 if Attach.holder?(e)
      end
      [edges, objects]
    end
  end
end
