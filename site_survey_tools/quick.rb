# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Commands that work straight from SketchUp's toolbar, menu and right-click menu,
  # with or without the window.
  module Quick
    MANY = 200 # with more than this selected, it is not looked at

    module_function

    # Whether each command can be used with this selection: see kind.
    NEEDS = { 'slice' => %w[line face lots], 'divide' => %w[line lots face], 'lines' => %w[lots line], 'text' => %w[lots line], 'points' => %w[ground], 'outline' => %w[ground] }.freeze

    # What is selected: 'line', 'lots', 'ground', 'solid', 'face' or nil. SketchUp
    # asks often, so this has to be quick.
    def kind
      model = Sketchup.active_model
      return nil if model.nil?
      picked = Builder.selected
      return nil if picked.empty? || picked.size > MANY
      kinds = Builder.chosen.map { |e| kind_of(e) }.compact
      %w[lots ground line face solid contours].find { |k| kinds.include?(k) }
    rescue StandardError
      nil
    end

    def kind_of(entity)
      return 'face' if entity.is_a?(Sketchup::Face)
      return nil unless Voids.container?(entity)
      return 'contours' if entity.get_attribute(Builder::DICT, 'owner_pid')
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
      with(mode == 'change' ? 'lines' : 'slice', mode == 'change' ? 'to edit' : 'to slice') { run('slice_start', 'mode' => mode) if closed? }
    end

    # The lines between lots, or the corners of a property line: whatever is selected.
    def edit_lines
      with('lines', 'to edit') { kind == 'line' ? run('edit_line') : run('slice_start', 'mode' => 'change') }
    end

    # Bearings, names and corner numbers.
    def edit_texts
      with('text', 'whose texts you want to change') { run('edit_texts') }
    end

    # Equal lots. What is divided already gets another line.
    def divide
      with('divide', 'to divide') { kind == 'lots' ? run('slice_start', 'mode' => 'slice') : (run('divide_lot') if closed?) }
    end

    # An open property line is fine, until a lot is needed. Then the missing side is
    # offered. false if it stays open.
    def closed?
      open = Actions.numbered_lines.reject { |g| g.get_attribute(Builder::DICT, 'closed') }
      return true if open.empty?
      begin
        side = Actions.closing(open[0]).last
        what = side ? "a straight side of #{Units.length(side[1])}, #{side[0]}" : 'nothing to add, as its two ends are at the same place'
        answer = UI.messagebox("This property line is open: a side is missing.\n\nYes: close it with #{what}, and go on.\nNo: draw the missing side yourself, straight or curved.\nCancel: leave it open.", MB_YESNOCANCEL)
      rescue ArgumentError => e # a straight side will not do
        answer = UI.messagebox("This property line is open: a side is missing.\n\n#{e.message}\n\nDraw the missing side yourself?", MB_YESNO) == IDYES ? IDNO : IDCANCEL
      end
      run('close_line') if answer == IDYES
      run('draw_missing') if answer == IDNO
      answer == IDYES && Actions.numbered_lines.all? { |g| g.get_attribute(Builder::DICT, 'closed') }
    end

    def with(need, what, &command)
      return command.call if can?(need)
      ground = NEEDS[need] == %w[ground] && the_ground
      if ground
        Actions.select_only([ground])
        return command.call
      end
      return UI.messagebox(NEEDS[need] == %w[ground] ? 'There is no ground to see yet. Draw it, or import survey points.' : 'There is no lot to see here. Draw one first with Draw Lot.') unless anything?(NEEDS[need])
      @asked = need
      Tools.choose(Tools::Choose.new(NEEDS[need], what, &command))
    end

    # The only ground in the model, or nil.
    def the_ground
      found = Sketchup.active_model.active_entities.grep(Sketchup::Group).select { |g| kind_of(g) == 'ground' && seen?(g) }
      found.size == 1 ? found[0] : nil
    end

    def anything?(kinds)
      look_again
      kinds.any? { |k| here[k] }
    end

    # Hidden things cannot be clicked, such as the property line that was divided.
    def seen?(entity)
      return false unless entity.visible?
      tag = entity.layer
      return true if tag.nil?
      return false unless tag.visible?
      folder = tag.respond_to?(:folder) ? tag.folder : nil # since SketchUp 2021
      while folder
        return false unless folder.visible?
        folder = folder.folder
      end
      true
    end

    # Somebody opened one of our groups, as with a double-click. What is changed by
    # hand in there is lost when it is drawn again, so its own tool is offered.
    def opened(model)
      inside = model.active_path && model.active_path.last
      found = inside && kind_of(inside)
      return if Builder.lot_data(inside) || !%w[line ground].include?(found) || (@told ||= {})[found]
      @told[found] = true
      offer(inside, found)
    end

    # We open this one ourselves, so there is nothing to warn about.
    def expected(group)
      (@told ||= {})[kind_of(group)] = true
    end

    def offer(group, found)
      title = found == 'ground' ? 'Edit Points' : 'Options'
      thing = found == 'ground' ? 'ground' : 'property line'
      note = UI::Notification.new(EXTENSION, "This #{thing} is drawn by Site Survey Tools. Changes made inside it by hand are lost when it is drawn again.")
      note.on_accept(title) do
        if group.valid?
          Builder.leave_groups
          Actions.select_only([group])
          found == 'ground' ? run('edit_topo') : Dialog.show('property')
        end
      end
      note.on_dismiss('Go On') { |_| nil }
      note.show
      (@notes ||= []) << note # kept, or it is swept away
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
      chosen = Sketchup.active_model.selection.size <= MANY ? Sketchup.active_model.selection.to_a : []
      return labels_menu(menu.add_submenu('Site Survey Tools')) if !chosen.empty? && chosen.all? { |e| Labels.label?(e) }
      found = kind
      return if found.nil? || (found == 'solid' && !one_ground?) || found == 'face'
      sub = menu.add_submenu('Site Survey Tools')
      case found
      when 'lots' then lots_menu(sub)
      when 'line' then line_menu(sub)
      when 'ground' then ground_menu(sub)
      when 'contours' then contour_menu(sub)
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

    # Of coordinate labels.
    def labels_menu(menu)
      state = Labels.state(Sketchup.active_model.selection.to_a)
      sub = menu.add_submenu('Style')
      state['names'].each do |name|
        item(sub, name, state['picked'] == [name]) { run('give_label_type', 'name' => name) }
      end
      item(menu, 'Bring Text Near') { run('labels_near') }
      item(menu, 'Place Labels') { run('place_labels') }
      item(menu, 'Open Panel') { Dialog.show('settings/labels') }
    end

    def one_ground?
      Sketchup.active_model.active_entities.grep(Sketchup::Group).count { |g| kind_of(g) == 'ground' } == 1
    end

    def lots_menu(menu)
      item(menu, 'Slice') { slice('slice') }
      item(menu, 'Edit Lines') { slice('change') }
      item(menu, 'Remove a Lot') { run('ask_remove') }
      item(menu, 'Edit Texts') { edit_texts }
      label_menu(menu)
      face_items(menu)
      menu.add_separator
      item(menu, 'Remove Subdivision') { run('remove_subdivision') }
      item(menu, 'Style...') { Dialog.show('style/lines') }
      papers_menu(menu)
      item(menu, 'Open Panel') { Dialog.show('start') }
    end

    def line_menu(menu)
      state = Actions.numbered_state || {}
      # Only what can be done: an open line has nothing to divide yet.
      if state['open']
        item(menu, 'Join Lines') { run('join_lines') } if Actions.open_pair
        sub = menu.add_submenu('Close the Lot')
        item(sub, 'With a Straight Side') { run('close_line') }
        item(sub, 'With a Curve') { run('draw_missing', 'shape' => 'arc') }
        item(sub, 'Draw the Missing Sides') { run('draw_missing') }
      end
      unless state['open'] && !state['closed']
        item(menu, 'Slice into Lots') { slice('slice') }
        item(menu, 'Divide into Equal Lots') { divide }
      end
      label_menu(menu)
      face_items(menu)
      menu.add_separator
      item(menu, 'Pick Corner 1') { run('pick_corner') } if state['closed']
      item(menu, 'Edit Lines') { run('edit_line') }
      item(menu, 'Edit Texts') { edit_texts }
      item(menu, 'Find Missing Bearings and Lengths...') { Dialog.show('property/sides') } if state['open']
      item(menu, 'Edit Bearings and Lengths...') { Dialog.show('property/sides') }
      item(menu, 'Reverse Direction') { run('reverse_corners') }
      item(menu, 'Style...') { Dialog.show('style/lines') }
      papers_menu(menu)
      item(menu, 'Open Panel') { Dialog.show('start') }
    end

    def face_items(menu)
      now = (Actions.label_state || {})['face']
      return if now.nil?
      item(menu, 'Face Inside', now) { run('set_face', 'on' => !now) }
      item(menu, 'Show Area in Entity Info') { run('check_area') } if Actions.one_to_read?
    end

    # What can be made of the lots.
    def papers_menu(menu)
      sub = menu.add_submenu('Papers and Planning')
      PAPERS.each { |title, page| item(sub, title) { Dialog.show("tools/#{page}") } }
    end

    PAPERS = [['Technical Description...', 'describe'], ['Lot Table...', 'table'], ['Save for Excel or CAD...', 'export'],
              ['Setback Lines...', 'setback'], ['Road or Easement...', 'road'], ['Check My Plan...', 'check']].freeze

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

    # The drawing scale of the scene that is chosen, or of a new one.
    def scene_scale
      page = Sketchup.active_model.pages.selected_page
      fields = page ? ["Scale of \"#{page.name}\" 1:"] : ['Name of the new scene', 'Scale 1:']
      typed = page ? [SurveyMath.plain(Scales.of(page))] : ['Drawing 1', SurveyMath.plain(Looks.base_scale)]
      begin
        typed = UI.inputbox(fields, typed.map(&:to_s), page ? 'Scale of This Scene' : 'No scene is chosen: make one of this view')
        return unless typed
        Scales.read(typed.last, 'Drawing scale')
        raise ArgumentError, 'Type a name for the scene that is not used yet' if page.nil? && (typed[0].strip.empty? || Sketchup.active_model.pages.any? { |q| q.name == typed[0].strip })
      rescue ArgumentError => e
        UI.messagebox(e.message)
        retry
      end
      fixed = Actions.fixed_texts.size
      paper = fixed > 0 && UI.messagebox("The texts of #{fixed} line(s) or lot(s) are the same at every scale. Write them in mm on paper, so that they fit this scene?", MB_YESNO) == IDYES
      with_name = page ? page.name : typed[0].strip
      run('set_scene_scale', 'name' => with_name, 'scale' => typed.last, 'paper' => paper)
    end

    def contour_menu(menu)
      item(menu, 'Contour Spacing...') { contour_spacing }
      item(menu, 'Contour Style...') { Dialog.show('style/contours') }
    end

    # Asks again with what was typed until it is right.
    def contour_spacing
      ground = Actions.grounds_picked.first
      return UI.messagebox('Select the ground or its contours first') unless ground
      typed = Contours.spacing_of(Builder.topo_data(ground)).map { |v| SurveyMath.plain(v) }
      begin
        typed = UI.inputbox(['Sub contour every (m)', 'Main contour every (m)'], typed, 'Contour Spacing (0 for none)')
        return unless typed
        Contours.spacing(*typed)
      rescue ArgumentError => e
        UI.messagebox(e.message)
        retry
      end
      run('set_contours', 'sub' => typed[0], 'main' => typed[1])
    end

    def ground_menu(menu)
      item(menu, 'Edit Points') { run('edit_topo') }
      item(menu, 'Edit Outline') { run('edit_outline') }
      menu.add_separator
      contour_menu(menu)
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

    # [title, icon, tip, tool it runs, block], in the order of the toolbar. Grey only when
    # the model has nothing to use it on; otherwise it asks you to click that.
    def commands
      [
        ['Draw Lot', 'draw', 'Click the corners of a lot, go on from an open line, or connect two lines', 'draw', -> { run('draw_lot') }],
        ['Divide', 'divide', 'Point at the road side, type how many lots, click. Tab: slice by hand', 'divide', -> { divide }],
        ['Slice Lots', 'slice', 'Cut a lot in two with a line', 'slice', -> { slice('slice') }],
        ['Edit Lines', 'lines', 'Drag any line or corner: of a property line, around lots or between them', 'lines', -> { edit_lines }],
        ['Edit Texts', 'text', 'Drag a bearing, name or corner number. Double-click one to change it', 'text', -> { edit_texts }],
        nil,
        ['Toposolid', 'ground', 'Click the outline of new ground', 'ground', -> { run('sketch_shape', 'purpose' => 'new', 'shape' => 'line') }],
        ['Edit Points', 'points', 'Raise, lower, add or delete points of the ground', 'points', -> { with('points', 'to shape') { run('edit_topo') } }],
        ['Cut and Backfill', 'cut', 'Cut the ground with footings and other solids, and see the volumes', 'cut', -> { cut }],
        nil,
        ['Place Labels', 'label', 'Click a point, then click where its northing and easting go', 'label', -> { run('place_labels') }],
        ['Inspect Coordinates', 'inspect', 'Read the northing, easting and elevation under the mouse', 'inspect', -> { run('inspect_points') }],
        ['Measure', 'measure', 'Bearing and distance between two points', 'measure', -> { run('measure') }]
      ]
    end

    # The buttons of the toolbar, few enough to know them all. The rest is in the menu.
    TOOLBAR = %w[draw divide lines text ground].freeze

    def on_toolbar?(icon)
      TOOLBAR.include?(icon)
    end

    TOOLS = { 'draw' => 'DrawLot', 'divide' => 'DivideLot', 'points' => 'EditPoints', 'label' => 'PlaceLabel', 'inspect' => 'InspectPoints', 'measure' => 'Measure', 'cut' => 'Cut', 'text' => 'EditTexts' }.freeze

    USES = { 'slice' => %w[line lots face], 'divide' => %w[line lots face], 'lines' => %w[lots line], 'text' => %w[lots line], 'points' => %w[ground], 'cut' => %w[ground] }.freeze
    CROWD = 20_000 # with more than this in the model it is not counted

    # Whether the model has something that a command can work on.
    def useful?(icon)
      uses = USES[icon]
      uses.nil? || uses.any? { |k| here[k] } || uses.include?(kind)
    rescue StandardError # never in the way of the toolbar
      true
    end

    # What there is where the user is working: { 'line' => true, ... }. SketchUp asks
    # many times a second, so it is kept until the model changes.
    def here
      model = Sketchup.active_model
      return {} unless model
      now = Time.now.to_f
      # Looked at again after a while too, in case a change went unseen.
      @here = nil if @here_of != model.object_id || (@here && now - @here_at > 5.0)
      @here ||= begin
        @here_of = model.object_id
        @here_at = now
        list = model.active_entities
        list.size > CROWD ? Hash.new(true) : find_kinds(list)
      end
    end

    def find_kinds(list)
      found = list.each_with_object({}) do |e, all|
        if e.is_a?(Sketchup::Face) then all['face'] ||= seen?(e)
        elsif e.is_a?(Sketchup::Group)
          k = Labels.label?(e) ? 'label' : kind_of(e)
          all[k] ||= seen?(e) if k
        end
      end
      found.merge('any' => list.size > 0)
    end

    def look_again
      @here = nil
    end

    # Pressed in while its tool runs.
    def state_of(need, icon = need)
      return MF_GRAYED unless useful?(icon)
      return MF_CHECKED if Guide.tool == 'Choose' && @asked == need # waiting for a click
      slicer = Tools::Slicer.active
      sketch = Tools::SketchTool.active
      on = case need
           when 'slice' then slicer && slicer.mode == 'slice'
           when 'divide' then Guide.tool == 'DivideLot' || (slicer && slicer.mode == 'slice' && kind == 'lots')
           when 'lines' then (slicer && slicer.mode == 'change') || Guide.tool == 'EditLine'
           when 'ground' then sketch && sketch.purpose == 'new'
           else Guide.tool && Guide.tool == TOOLS[need]
           end
      on ? MF_CHECKED : MF_ENABLED
    end
  end
end
