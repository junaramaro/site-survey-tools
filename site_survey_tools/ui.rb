# encoding: UTF-8
# frozen_string_literal: true

# Menu, toolbar and dialog.
require 'json'

module SiteSurveyTools
  module Dialog
    ALLOWED = %w[check_boundary create_boundary load_courses pick_corner reverse_corners reset_corners close_line draw_missing set_join_sides find_missing join_lines join_drawn join_table update_line edit_line edit_texts set_contours set_scales scales_page set_scene_scale deselect create_topo set_detail
                 slice_start set_lot set_rest set_ground remove_slice ask_remove remove_choice remove_lot put_lot_back slice_options set_labels set_face check_area give_style
                 check_auto create_auto pick_direction remove_subdivision finish_tool edit_topo reset_topo
                 tool_options apply_point add_point set_placing
                 get_coordinates pick_reference set_north pick_north north_scenes show_north set_reference save_origin reset_origin
                 inspect_points place_labels save_label_type new_label_type
                 delete_label_type assign_label_type update_labels labels_one_size labels_near text_settings
                 sketch_shape sketch_edit sketch_finish slope_ground support_ground edit_outline unlink_topo about help start draw_lot divide_lot looks_get looks_save looks_duplicate looks_rename looks_delete looks_use looks_apply looks_colors scale_from_view set_scale match_color
                 cut_info cut_add cut_copies cut_unlisted cut_pick cut_draw cut_set cut_remove cut_update
                 cut_mark cut_show cut_swell cut_select open_doctor].freeze

    # Tells the dialog when something else is selected.
    class SelectionWatcher < Sketchup::SelectionObserver
      %i[onSelectionBulkChange onSelectionCleared onSelectionAdded onSelectionRemoved].each do |event|
        define_method(event) { |*_| Dialog.context_changed }
      end
    end

    # Follows the user to another model.
    class ModelWatcher < Sketchup::AppObserver
      %i[onNewModel onOpenModel onActivateModel].each do |event|
        define_method(event) { |model| Dialog.watch(model) }
      end
    end

    class << self
      attr_accessor :debug
    end

    module_function

    def show(tab = 'property')
      if @dialog && @dialog.visible?
        @dialog.bring_to_front
        @dialog.execute_script("showTab(#{tab.to_json})")
        return
      end
      @tab = tab
      @dialog = UI::HtmlDialog.new(
        dialog_title: 'Site Survey Tools', preferences_key: 'SiteSurveyTools',
        width: 560, height: 720, min_width: 460, min_height: 500,
        resizable: true, style: UI::HtmlDialog::STYLE_DIALOG
      )
      @dialog.set_file(File.join(PATH, 'dialog.html'))

      @dialog.add_action_callback('ready') do |_|
        version_changed
        @dialog.execute_script("setFonts(#{Looks.fonts.to_json})")
        @dialog.execute_script("showTab(#{@tab.to_json})")
        start_watching
        asking = Tools::RemoveLot.active # it can be what opened the window
        if asking
          tool_changed('remove_lot')
          removing_changed(asking.state)
        end
      end
      @dialog.add_action_callback('browse') do |_, kind|
        filter = kind == 'csv' ? 'CSV Files|*.csv;*.txt||' : 'CSV or DXF Files|*.csv;*.txt;*.dxf||'
        path = UI.openpanel('Choose a file', '', filter)
        @dialog.execute_script("setFile(#{path.tr('\\', '/').to_json})") if path
      end
      @dialog.add_action_callback('run') { |_, name, json| run(name, json) }
      @dialog.set_on_closed { stop_watching }
      @dialog.show
    end

    # --- following the selection ---------------------------------------------

    def start_watching
      stop_watching
      @model_watcher = ModelWatcher.new
      Sketchup.add_observer(@model_watcher)
      watch(Sketchup.active_model)
    end

    def watch(model)
      @watched.remove_observer(@watcher) if @watched && @watcher
      @watcher = SelectionWatcher.new
      @watched = model.selection
      @watched.add_observer(@watcher)
      context_changed
    end

    def stop_watching
      Sketchup.remove_observer(@model_watcher) if @model_watcher
      @watched.remove_observer(@watcher) if @watched && @watcher
      @model_watcher = @watched = @watcher = nil
    end

    # Waits a moment, because one click can send several events.
    def context_changed
      return if @context_waiting
      @context_waiting = true
      UI.start_timer(0.05, false) do
        @context_waiting = false
        send_context
      end
    end

    # The version that runs, and one that waits for SketchUp to be restarted.
    def version_changed
      @dialog.execute_script("setVersion(#{VERSION.to_json}, #{Update.waiting.to_json})") if open?
    end

    def send_context
      return unless @dialog && @dialog.visible?
      info = begin
        Actions.context
      rescue StandardError # something half-deleted or damaged is selected
        { 'kind' => nil, 'edges' => 0, 'labels' => 0, 'clip' => false, 'solids' => 0 }
      end
      @dialog.execute_script("setContext(#{JSON.generate(info)})")
    end

    # name: the running tool, or nil when it ends. mode: its variant, if any.
    def tool_changed(name, mode = nil)
      Guide.running(name)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setTool(#{JSON.generate({ 'name' => name, 'mode' => mode })})")
    end

    # How high new points go.
    def placing_changed(info)
      @dialog.execute_script("setPlacing(#{JSON.generate(info)})") if open?
    end

    # Shows the voids of a toposolid after a tool changed them.
    def cut_changed(result)
      return unless @dialog && @dialog.visible?
      reply(result.merge('ok' => true))
    end

    def sketch_changed(info)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setSketch(#{JSON.generate(info)})")
    end

    # Enter was pressed in the model: the dialog finishes with its own values.
    def sketch_done
      return @dialog.execute_script('finishSketch()') if open?
      tool = Tools::SketchTool.active
      Quick.run('sketch_finish', {}) if tool && tool.purpose == 'new'
    end

    # A problem found by a tool: in the dialog if it is open.
    def open?
      !@dialog.nil? && @dialog.visible?
    end

    # The help page, at a topic. It is a window of its own, to read beside the work.
    def help(topic = nil)
      @topic = topic.to_s[/\A[a-z]+\z/] || 'start'
      if @help && @help.visible?
        @help.bring_to_front
        @help.execute_script("goTo(#{@topic.to_json})")
        return
      end
      @help = UI::HtmlDialog.new(
        dialog_title: 'Site Survey Tools Help', preferences_key: 'SiteSurveyToolsHelp',
        width: 900, height: 720, min_width: 420, min_height: 400,
        resizable: true, style: UI::HtmlDialog::STYLE_DIALOG
      )
      @help.set_file(File.join(PATH, 'help.html'))
      @help.add_action_callback('ready') do |_|
        @help.execute_script("setVersion(#{VERSION.to_json}); goTo(#{@topic.to_json})")
      end
      @help.show
    end

    def tell(message)
      return UI.messagebox(message) unless open?
      reply({ 'ok' => false, 'message' => message })
    end

    def color_matched(hex)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setMatched(#{hex.to_json})")
    end

    def north_changed(result)
      return unless @dialog && @dialog.visible?
      reply(result.merge('ok' => true))
    end

    # The lot that is being removed, and who can get it.
    def removing_changed(info)
      @dialog.execute_script("setRemoving(#{JSON.generate(info)})") if open?
    end

    # What a tool did, in the window if it is open.
    def told(result)
      return reply(result.merge('ok' => true)) if open?
      Guide.say(result['message'].to_s.tr("\n", ' '))
    end

    # What is chosen with the slicing tool.
    def slicer_changed(info)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setSlicer(#{JSON.generate(info)})")
    end

    def run(name, json)
      raise ArgumentError, "Unknown action: #{name}" unless ALLOWED.include?(name)
      result = Actions.public_send(name, JSON.parse(json))
      reply(result.merge('ok' => true))
      context_changed if name.end_with?('_corners') || name == 'unlink_topo'
    rescue ArgumentError => e
      reply({ 'ok' => false, 'message' => e.message })
    rescue StandardError => e
      # Type  SiteSurveyTools::Dialog.debug = true  in the Ruby Console for details.
      puts "SiteSurveyTools: #{e.class}: #{e.message}\n#{e.backtrace.first(8).join("\n")}" if debug
      reply({ 'ok' => false, 'message' => "Unexpected error: #{e.message}" })
    end

    # Shows the point(s) picked in the model in the dialog's fields.
    def selection_changed(info)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setSelection(#{JSON.generate(info)})")
    end

    def direction_picked(text)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setDirection(#{text.to_json})")
    end

    def reference_picked(info)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setReference(#{JSON.generate(info)})")
    end

    def point_inspected(text)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setInspected(#{text.to_json})")
    end

    def reply(result)
      @dialog.execute_script("onResult(#{JSON.generate(result)})")
    end

    def command(title, tab, icon, tip, &block)
      cmd = UI::Command.new(title, &(block || -> { Dialog.show(tab) }))
      # Before SketchUp 2027, toolbars on the Mac only draw PDF icons.
      pdf = Sketchup.platform == :platform_osx && Sketchup.version.to_i < 27
      path = File.join(PATH, 'icons', "#{icon}.#{pdf ? 'pdf' : 'svg'}")
      cmd.small_icon = path
      cmd.large_icon = path
      cmd.tooltip = tab ? "Open the Panel: #{title}" : title
      cmd.status_bar_text = tip
      cmd
    end

    unless file_loaded?(__FILE__)
      property = command('Property Line', 'property', 'property',
                         'Create property lines from bearings, CSV, DXF or edges')
      topo = command('Toposolid', 'topo', 'topo', 'Create a topo solid from XYZ points')

      subdivide = command('Subdivide Lot', 'subdivide', 'subdivide',
                          'Split a property line into lots by area')

      coordinates = command('Coordinates', 'settings', 'coordinates',
                            'Set, inspect and label the northing and easting of points')

      menu = UI.menu('Extensions').add_submenu('Site Survey Tools')
      # What is drawn in the model first, and the window with everything else after it.
      quick = Quick.commands.map do |title, icon, tip, need, block|
        next menu.add_separator && nil unless title
        cmd = command(title, nil, icon, tip) { block.call }
        cmd.set_validation_proc { Quick.state_of(need, icon) }
        menu.add_item(cmd)
        cmd
      end
      menu.add_item('Edit Ground Outline') { Quick.with('outline', 'to change the outline of') { Quick.run('edit_outline') } }
      menu.add_separator
      menu.add_item(property)
      menu.add_item(subdivide)
      menu.add_item(topo)
      menu.add_item(coordinates)

      menu.add_separator
      menu.add_item('Style Settings') { Dialog.show('style') }
      menu.add_item('Scale of This Scene...') { Quick.scene_scale }
      menu.add_item('Start Here') { Dialog.show('home') }
      hints = menu.add_item('Show Hints in the Drawing') { Guide.on = !Guide.on? }
      menu.set_validation_proc(hints) { Guide.on? ? MF_CHECKED : MF_ENABLED }
      menu.add_item('Help') { Dialog.help }
      menu.add_item('Update from File...') { Update.start }
      menu.add_item('About Site Survey Tools') { UI.messagebox(Actions.about_text) }

      toolbar = UI::Toolbar.new('Site Survey Tools')
      quick.each { |cmd| cmd ? toolbar.add_item(cmd) : toolbar.add_separator }
      toolbar.add_separator
      toolbar.add_item(property)
      toolbar.add_item(subdivide)
      toolbar.add_item(topo)
      toolbar.add_item(coordinates)
      toolbar.restore
      # The very first time, somebody may not know where to begin.
      unless Sketchup.read_default('SiteSurveyTools', 'welcomed', false)
        Sketchup.write_default('SiteSurveyTools', 'welcomed', true)
        UI.start_timer(1.5, false) { Dialog.show('home') }
      end

      UI.add_context_menu_handler { |context| Quick.fill(context) }

      file_loaded(__FILE__)
    end
  end
end
