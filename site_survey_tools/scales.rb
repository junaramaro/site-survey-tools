# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Drawing scales of scenes. A model has one drawing scale; a scene can have another.
  # As soon as there are two, everything sized in mm on paper is made once for each
  # scale, each on a tag of its own, and every scene shows only the tag of its scale. So
  # a scene is right in LayOut too, and nothing is redrawn when scenes are switched.
  module Scales
    TAG = 'Survey - Scale 1 to '
    MOST = 6 # different scales in one model
    TAGS_OF_PAGE = 32 # PAGE_USE_LAYER_VISIBILITY

    module_function

    def model
      Sketchup.active_model
    end

    # The scales everything is drawn for; empty when there is only one.
    def sets
      list = JSON.parse(model.get_attribute(Builder::DICT, 'scales') || '[]')
      list.is_a?(Array) && list.size > 1 ? list.map(&:to_f) : []
    rescue JSON::ParserError
      []
    end

    # Runs the block once with ents, or once for every scale with a group in it.
    def each(ents, sized)
      list = sized ? sets : []
      return yield(ents) if list.empty? || ents.is_a?(Texts::List)
      list.each do |scale|
        group = ents.add_group
        group.name = "Scale 1:#{SurveyMath.plain(scale)}"
        group.layer = tag(scale)
        Looks.at_scale(scale) { yield(group.entities) }
        group.erase! if group.valid? && group.entities.size.zero?
      end
    end

    def tag_name(scale)
      TAG + SurveyMath.plain(scale)
    end

    def tag(scale)
      model.layers[tag_name(scale)] || begin
        made = model.layers.add(tag_name(scale))
        # A new tag shows in all scenes until told otherwise.
        model.pages.each { |page| page.set_visibility(made, same?(of(page), scale)) if page.use_hidden_layers? }
        made.visible = same?(wanted, scale)
        made
      end
    end

    def same?(a, b)
      (a - b).abs < 1e-6
    end

    # The scale typed for a scene, or nil.
    def own(page)
      scale = page.get_attribute(Builder::DICT, 'scale').to_f
      scale > 0 ? scale : nil
    end

    # The scale of a scene. A scene that was made from another one shows the same tag, so
    # it has that scale.
    def of(page)
      own(page) || seen(page) || Looks.base_scale
    end

    def seen(page)
      return nil unless page.use_hidden_layers?
      hidden = (page.layers || []).map(&:name)
      shown = sets.reject { |scale| hidden.include?(tag_name(scale)) }
      # That of the model is none of its own: it follows when the model gets another.
      shown.size == 1 && !same?(shown[0], Looks.base_scale) ? shown[0] : nil
    end

    # The scale of the scene that is on the screen.
    def wanted
      page = model.pages.selected_page
      page ? of(page) : Looks.base_scale
    end

    # The set of texts that can be seen now; nil when there is only one.
    def shown
      list = sets
      return nil if list.empty?
      seen = list.select { |scale| (t = model.layers[tag_name(scale)]) && t.visible? }
      return seen[0] if seen.size == 1
      list.find { |scale| same?(scale, wanted) } || list[0]
    end

    # What is sized in mm on paper: [lines, grounds, labels].
    def sized
      lines = Looks.targets('lines', 'all').select { |g| Looks.on_paper?(Looks.of(g)) }
      grounds = Looks.targets('contours', 'all').select { |g| Contours.wide?(Looks.of(g)) }.map { |g| Actions.ground_of(g) }.compact
      flat = Labels.types.select { |_, t| t['style'] == 'flat' }.keys
      [lines, grounds, Labels.all.select { |g| flat.include?(g.get_attribute(Builder::DICT, 'type')) }]
    end

    def read(text, what)
      scale = SurveyMath.field(text.to_s.sub(/\A\s*1\s*:\s*/, ''), what, 0.0)
      raise ArgumentError, "#{what}: type a number of more than 0, such as 200 for 1:200" unless scale > 0
      raise ArgumentError, "#{what}: 1:#{SurveyMath.plain(scale)} is too small to be right. 1:100000 is the most." if scale > 100_000
      scale
    end

    # base: the scale of the model. own: { scene => its scale, or nil for that of the
    # model }; scenes that are not named keep theirs. Within an operation.
    def set(base, own = {})
      pages = model.pages.to_a
      now = pages.map { |page| [page, own.key?(page) ? own[page] : (own(page) || seen(page))] }
      list = ([base] + now.map(&:last).compact).uniq.sort
      raise ArgumentError, "That makes #{list.size} different scales. Use #{MOST} at most, since every text is made once for each." if list.size > MOST
      Looks.drawing_scale = base
      now.each { |page, scale| scale ? page.set_attribute(Builder::DICT, 'scale', scale) : page.delete_attribute(Builder::DICT, 'scale') }
      old = sets
      model.set_attribute(Builder::DICT, 'scales', JSON.generate(list.size > 1 ? list : []))
      parts = redraw
      show_in_scenes
      drop(old - sets)
      parts
    end

    def redraw
      lines, grounds, labels = sized
      grounds.each { |g| Builder.redraw_contours(g) }
      lines.each { |g| Looks.redraw_line(g, Looks.of(g)) }
      Labels.refresh(labels)
      [lines.size, grounds.size, labels.size]
    end

    # Every scene shows the tag of its scale and hides the others.
    def show_in_scenes(list = sets)
      return if list.empty?
      model.pages.each do |page|
        scale = of(page)
        remember_tags(page) if own(page) && !page.use_hidden_layers?
        next unless page.use_hidden_layers?
        list.each { |s| page.set_visibility(tag(s), same?(s, scale)) }
      end
      now = wanted
      list.each { |s| tag(s).visible = same?(s, now) }
    end

    # A scene can only show its own tag when it saves which tags are visible. It starts
    # with what can be seen now.
    def remember_tags(page)
      page.use_hidden_layers = true
      model.layers.each { |layer| page.set_visibility(layer, layer.visible?) }
    end

    # Tags of scales that are not used any more.
    def drop(scales)
      scales.each do |scale|
        layer = model.layers[tag_name(scale)]
        model.layers.remove(layer) if layer && model.layers.respond_to?(:remove)
      end
    end

    # For the window: the scale of the model, and of every scene.
    def state
      { 'base' => Looks.scale_set? ? SurveyMath.plain(Looks.base_scale) : nil,
        'scenes' => model.pages.map { |page| { 'name' => page.name, 'scale' => (s = own(page) || seen(page)) ? SurveyMath.plain(s) : '' } } }
    end
  end
end
