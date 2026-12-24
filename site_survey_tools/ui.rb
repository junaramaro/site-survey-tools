# encoding: UTF-8
# frozen_string_literal: true

# Menu, toolbar and dialog.
require 'json'

module SiteSurveyTools
  module Dialog
    ALLOWED = %w[check_boundary create_boundary load_courses pick_corner reverse_corners reset_corners create_topo
                 check_subdivide create_subdivide load_subdivision update_subdivide
                 move_lines apply_lot pick_direction pick_side lot_areas place_division remove_subdivision finish_tool edit_topo reset_topo
                 tool_options apply_point add_point
                 get_coordinates pick_reference set_reference save_origin reset_origin
                 inspect_points place_labels save_label_type new_label_type
                 delete_label_type assign_label_type update_labels
                 sketch_shape sketch_edit sketch_finish slope_ground support_ground edit_outline about looks_get looks_save looks_duplicate looks_rename looks_delete looks_use looks_apply looks_colors match_color
                 cut_info cut_add cut_copies cut_pick cut_draw cut_set cut_remove cut_update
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
        @dialog.execute_script("setVersion(#{VERSION.to_json})")
        @dialog.execute_script("setFonts(#{Looks.fonts.to_json})")
        @dialog.execute_script("showTab(#{@tab.to_json})")
        start_watching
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
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setTool(#{JSON.generate({ 'name' => name, 'mode' => mode })})")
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
      return unless @dialog && @dialog.visible?
      @dialog.execute_script('finishSketch()')
    end

    # A problem found by a tool: in the dialog if it is open.
    def tell(message)
      return UI.messagebox(message) unless @dialog && @dialog.visible?
      reply({ 'ok' => false, 'message' => message })
    end

    def color_matched(hex)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setMatched(#{hex.to_json})")
    end

    def side_picked(number)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setSide(#{number.to_i})")
    end

    def run(name, json)
      raise ArgumentError, "Unknown action: #{name}" unless ALLOWED.include?(name)
      result = Actions.public_send(name, JSON.parse(json))
      reply(result.merge('ok' => true))
      context_changed if name.end_with?('_corners')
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

    # Shows the lot picked in the model; nil when the tool ends.
    def lot_changed(info)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setLot(#{JSON.generate(info)})")
    end

    # point: a place on the line, when two points were clicked.
    def direction_picked(text, point = nil)
      return unless @dialog && @dialog.visible?
      @dialog.execute_script("setDirection(#{text.to_json}, #{point.to_json})")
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

    def command(title, tab, icon, tip)
      cmd = UI::Command.new(title) { Dialog.show(tab) }
      # Before SketchUp 2027, toolbars on the Mac only draw PDF icons.
      pdf = Sketchup.platform == :platform_osx && Sketchup.version.to_i < 27
      path = File.join(PATH, 'icons', "#{icon}.#{pdf ? 'pdf' : 'svg'}")
      cmd.small_icon = path
      cmd.large_icon = path
      cmd.tooltip = title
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
      menu.add_item(property)
      menu.add_item(subdivide)
      menu.add_item(topo)
      menu.add_item(coordinates)
      { 'Edit Toposolid Points' => :edit_topo, 'Edit Toposolid Outline' => :edit_outline, 'Move Lot Division Lines' => :move_lines,
        'Inspect Coordinates' => :inspect_points, 'Place Coordinate Labels' => :place_labels }.each do |title, action|
        menu.add_item(title) do
          begin
            Actions.public_send(action, {})
          rescue ArgumentError => e
            UI.messagebox(e.message)
          end
        end
      end

      menu.add_separator
      menu.add_item('Style Settings') { Dialog.show('style') }
      menu.add_item('About Site Survey Tools') { UI.messagebox(Actions.about_text) }

      toolbar = UI::Toolbar.new('Site Survey Tools')
      toolbar.add_item(property)
      toolbar.add_item(subdivide)
      toolbar.add_item(topo)
      toolbar.add_item(coordinates)
      toolbar.restore

      file_loaded(__FILE__)
    end
  end
end
