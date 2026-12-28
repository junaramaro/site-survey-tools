# encoding: UTF-8
# frozen_string_literal: true

require 'sketchup.rb'
require 'extensions.rb'

module SiteSurveyTools
  # SketchUp loads this file at once when a newer version is installed, but the rest
  # only after a restart. So the number stays that of the code that runs.
  VERSION = '4.11.2' unless const_defined?(:VERSION, false)

  # On Windows Ruby can mislabel the encoding of __FILE__, which breaks loading
  # when the user name has accents or non-Latin letters.
  file = __FILE__.dup
  file.force_encoding('UTF-8') if file.respond_to?(:force_encoding)
  PATH = File.join(File.dirname(file), 'site_survey_tools').freeze unless const_defined?(:PATH, false)

  unless file_loaded?(__FILE__)
    extension = SketchupExtension.new('Site Survey Tools', File.join(PATH, 'main'))
    extension.version = VERSION
    extension.creator = 'JNR Site Survey Tools'
    extension.copyright = '2026'
    extension.description = 'Property lines from survey data and topo solids from XYZ points (CSV, DXF or CAD geometry).'
    Sketchup.register_extension(extension, true)
    EXTENSION = extension
    file_loaded(__FILE__)
  end
end
