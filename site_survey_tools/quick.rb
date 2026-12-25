# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Commands that work straight from SketchUp's toolbar, menu and right-click menu,
  # with or without the window.
  module Quick
    MANY = 200 # with more than this selected, it is not looked at

    module_function

    # Whether each command can be used with this selection: see kind.
    NEEDS = { 'slice' => %w[line face lots], 'lines' => %w[lots], 'points' => %w[ground], 'outline' => %w[ground] }.freeze

    # What is selected: 'line', 'lots', 'ground', 'solid', 'face' or nil. SketchUp
    # asks often, so this has to be quick.
    def kind
      model = Sketchup.active_model
      return nil if model.nil? || model.selection.empty? || model.selection.size > MANY
      kinds = Builder.chosen.map { |e| kind_of(e) }.compact
      %w[lots ground line face solid].find { |k| kinds.include?(k) }
    rescue StandardError
      nil
    end

    def kind_of(entity)
      return 'face' if entity.is_a?(Sketchup::Face)
      return nil unless Voids.container?(entity)
      case entity.get_attribute(Builder::DICT, 'kind')
      when 'subdivision' then 'lots'
      when 'property_line' then Builder.lot_data(entity) ? 'lots' : 'line'
      when 'toposolid' then 'ground'
      when nil then Voids.candidate?(entity) ? 'solid' : nil
      end
    end

    def can?(name)
      !NEEDS.key?(name) || NEEDS[name].include?(kind)
    end

    # Runs an action of the window. What it has to say goes to the window if that is
    # open, to a message box if it is a problem, and else to the status bar.
    def run(name, values = {})
      return Dialog.run(name, JSON.generate(values)) if Dialog.open?
      result = Actions.public_send(name, values)
      text = result['message'].to_s
      result['warn'] ? UI.messagebox(text) : Sketchup.status_text = text.tr("\n", ' ')
      nil
    rescue ArgumentError => e
      UI.messagebox(e.message)
      nil
    rescue StandardError => e
      puts "SiteSurveyTools: #{e.class}: #{e.message}\n#{e.backtrace.first(8).join("\n")}" if Dialog.debug
      UI.messagebox("Unexpected error: #{e.message}")
      nil
    end

    def slice(mode)
      run('slice_start', 'mode' => mode)
    end

    # Cuts with the selected solids, or lets you click them. The window shows the
    # volumes.
    def cut
      solids = Sketchup.active_model.selection.size <= MANY && Sketchup.active_model.selection.any? { |e| Voids.candidate?(e) }
      run(solids ? 'cut_add' : 'cut_pick')
      Dialog.show('topo')
    end

    # --- right-click ---------------------------------------------------------------

    def fill(menu)
      found = kind
      return if found.nil? || (found == 'solid' && !one_ground?) || found == 'face'
      sub = menu.add_submenu('Site Survey Tools')
      case found
      when 'lots' then lots_menu(sub)
      when 'line' then line_menu(sub)
      when 'ground' then ground_menu(sub)
      else item(sub, 'Cut the Toposolid with This') { cut }
      end
    rescue StandardError => e # never in the way of SketchUp's own menu
      puts "SiteSurveyTools: menu: #{e.class}: #{e.message}" if Dialog.debug
    end

    def item(menu, title, on = nil, &block)
      made = menu.add_item(title, &block)
      menu.set_validation_proc(made) { on ? MF_CHECKED : MF_ENABLED } unless on.nil?
      made
    end

    def one_ground?
      Sketchup.active_model.active_entities.grep(Sketchup::Group).count { |g| kind_of(g) == 'ground' } == 1
    end

    def lots_menu(menu)
      item(menu, 'Slice') { slice('slice') }
      item(menu, 'Edit Lines') { slice('change') }
      label_menu(menu)
      menu.add_separator
      item(menu, 'Remove Subdivision') { run('remove_subdivision') }
      item(menu, 'Areas and Options...') { Dialog.show('subdivide') }
    end

    def line_menu(menu)
      item(menu, 'Slice into Lots') { slice('slice') }
      item(menu, 'Divide Automatically...') { Dialog.show('subdivide') }
      label_menu(menu)
      menu.add_separator
      item(menu, 'Pick Corner 1') { run('pick_corner') }
      item(menu, 'Reverse Direction') { run('reverse_corners') }
      item(menu, 'Options...') { Dialog.show('property') }
    end

    def label_menu(menu)
      now = Actions.label_state
      return unless now
      sub = menu.add_submenu('Label')
      { 'both' => 'Name and Area', 'name' => 'Name', 'area' => 'Area', 'none' => 'None' }.each do |key, title|
        item(sub, title, now['caption'] == key) { labels('caption' => key) }
      end
      sub.add_separator
      item(sub, 'Bearings and Distances', now['bearings'] ? true : false) { labels('bearings' => !now['bearings']) }
      item(sub, 'Corner Numbers', now['corners'] ? true : false) { labels('corners' => !now['corners']) }
    end

    def labels(change)
      now = Actions.label_state || {}
      run('set_labels', { 'caption' => now['caption'], 'corners' => now['corners'] == true, 'name' => '' }.merge(change))
    end

    def ground_menu(menu)
      item(menu, 'Edit Points') { run('edit_topo') }
      item(menu, 'Edit Outline') { run('edit_outline') }
      menu.add_separator
      item(menu, 'Cut with Solids...') { cut }
      if cut?
        item(menu, 'Update Cuts') { run('cut_update') }
        shown = Builder.topo_data(Builder.selected_toposolid)['show'] || 'dug'
        item(menu, 'Show after Backfilling', shown == 'filled') { run('cut_show', 'show' => shown == 'filled' ? 'dug' : 'filled') }
      end
      menu.add_separator
      item(menu, 'Volumes and Options...') { Dialog.show('topo') }
    end

    def cut?
      ground = Builder.selected_toposolid
      ground && !(Builder.topo_data(ground)['voids'] || []).empty?
    end

    # --- toolbar --------------------------------------------------------------------

    # [title, icon, tip, what it needs, block], in the order of the toolbar.
    def commands
      [
        ['Slice Lots', 'slice', 'Cut the selected parcel or lots with a line', 'slice', -> { slice('slice') }],
        ['Edit Lines', 'lines', 'Move, turn or delete the lines between the selected lots', 'lines', -> { slice('change') }],
        ['Edit Points', 'points', 'Raise, lower, add or delete points of the selected toposolid', 'points', -> { run('edit_topo') }],
        ['Cut and Backfill', 'cut', 'Cut the toposolid with footings and other solids, and see the volumes', nil, -> { cut }],
        ['Inspect Coordinates', 'inspect', 'Read the northing, easting and elevation of any point', nil, -> { run('inspect_points') }],
        ['Place Labels', 'label', 'Put coordinate labels in the model', nil, -> { run('place_labels') }]
      ]
    end

    # Pressed in while its tool runs, grey while it cannot be used.
    def state_of(need)
      tool = Tools::Slicer.active
      return MF_CHECKED if tool && need == { 'slice' => 'slice', 'change' => 'lines' }[tool.mode]
      need.nil? || tool || can?(need) ? MF_ENABLED : MF_GRAYED
    end
  end
end
