# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  MIN_SKETCHUP = 17 # persistent ids and HtmlDialog

  if Sketchup.version.to_i < MIN_SKETCHUP
    UI.messagebox('Site Survey Tools needs SketchUp 2017 or newer.')
  else
    %w[survey_math units outline readers tin earth detail mesh_cut topo_edit subdivide slices lot_removal texts contours scales builder looks north voids attach labels sketch lock guide tools void_tools sketch_tools slice_tool remove_tool text_tool direct missing actions plots documents lot_table setbacks plan_tools plan_check faces join sides quick update ui follow partners contour_keeper].each do |name|
      Sketchup.require(File.join(PATH, name))
    end
    Tools.guard_all
    ContourKeeper.start
    # Once everything is loaded, whatever the order.
    UI.start_timer(0, false) { Partners.join }
  end
end
