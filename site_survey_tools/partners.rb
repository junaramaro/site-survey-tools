# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Works together with JNR Align & Distribute: tells it which objects of this
  # extension must not be moved on their own. It works the same without it.
  # What the two rely on is listed in rule.md.
  module Partners
    ID = 'site_survey_tools'

    module_function

    # Cheap, and safe to repeat: the other extension may be loaded later than this
    # one, be turned on later, or be loaded again.
    def join
      return false unless align?
      ::JNR::AlignDistribute.guard(ID) { |entity, _move| reason(entity) }
      true
    rescue StandardError => e
      puts "SiteSurveyTools: JNR Align & Distribute: #{e.class}: #{e.message}" if Dialog.debug
      false
    end

    def align?
      return false unless defined?(::JNR::AlignDistribute::API_VERSION)
      ::JNR::AlignDistribute::API_VERSION.to_i >= 1 && ::JNR::AlignDistribute.respond_to?(:guard)
    end

    # The end of a sentence that starts with the name of the object, or nil.
    def reason(entity)
      return 'points at a fixed spot. Move its text with the Move tool.' if Labels.label?(entity)
      return nil unless inside_subdivision?(entity)
      'is part of a subdivision. Close that group and move the whole subdivision, or use Edit Lines.'
    end

    # Lots share their lines, so one of them never moves alone.
    def inside_subdivision?(entity)
      return false if entity.parent.is_a?(Sketchup::Model)
      box = Builder.around(entity)
      box && Builder.subdivision_box(box) ? true : false
    end
  end
end
