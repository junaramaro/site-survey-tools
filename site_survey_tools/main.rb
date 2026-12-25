# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  MIN_SKETCHUP = 17 # persistent ids and HtmlDialog

  if Sketchup.version.to_i < MIN_SKETCHUP
    UI.messagebox('Site Survey Tools needs SketchUp 2017 or newer.')
  else
    %w[survey_math readers tin earth mesh_cut topo_edit subdivide slices builder looks north voids labels sketch lock tools void_tools sketch_tools slice_tool actions ui follow contour_keeper].each do |name|
      Sketchup.require(File.join(PATH, name))
    end
    ContourKeeper.start
  end
end
