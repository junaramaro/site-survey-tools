# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Metres or feet, for lengths and areas that are shown, drawn and typed. Inside, all
  # sizes are metres. Heights and coordinates always stay in metres.
  module Units
    FOOT = 0.3048
    CHOICES = %w[model m ft].freeze # model: as SketchUp itself is set
    LENGTHS = { nil => nil, 'm' => 1.0, 'mm' => 0.001, 'cm' => 0.01, 'ft' => FOOT, "'" => FOOT, 'feet' => FOOT, 'foot' => FOOT, 'usft' => 1200.0 / 3937.0 }.freeze
    LENGTH = /\A(.*?)\s*(usft|mm|cm|m|ft|feet|foot|')?\.?\z/i.freeze
    AREA = /\A(.*?)\s*(sq\.?\s*m|sqm|m2|m\u00B2|sq\.?\s*ft|sqft|ft2|ft\u00B2|ha|acres?|ac)?\.?\z/i.freeze

    module_function

    def model
      Sketchup.active_model
    end

    # What was chosen for this model. Projects from before version 5 stay in metres.
    def choice
      kept = model.get_attribute(Builder::DICT, 'units')
      return kept if CHOICES.include?(kept)
      older? ? 'm' : 'model'
    end

    # Whether we drew something in this model before it had units.
    def older?
      list = model.entities
      list.grep(Sketchup::Group).any? { |g| g.get_attribute(Builder::DICT, 'kind') }
    end

    # Belongs inside an operation: from here on the model knows its units.
    def settle
      return if model.get_attribute(Builder::DICT, 'units')
      now = choice
      model.set_attribute(Builder::DICT, 'units', now)
      model.set_attribute(Builder::DICT, 'units_drawn', unit)
    end

    def unit
      now = choice
      now == 'model' ? of_sketchup : now
    end

    # Feet for inches, feet and yards. 0 to 5: inches, feet, mm, cm, m, yards.
    def of_sketchup
      [0, 1, 5].include?(model.options['UnitsOptions']['LengthUnit']) ? 'ft' : 'm'
    rescue StandardError # a model that does not say
      'm'
    end

    def feet?
      unit == 'ft'
    end

    def factor
      feet? ? FOOT : 1.0
    end

    def name
      feet? ? 'ft' : 'm'
    end

    def area_name
      feet? ? 'sq.ft' : 'sq.m'
    end

    # --- shown

    def number(metres, decimals = 2)
      format("%.#{decimals}f", metres / factor)
    end

    def length(metres, decimals = 2)
      "#{number(metres, decimals)} #{name}"
    end

    def area_number(sq_m, decimals = 2)
      format("%.#{decimals}f", sq_m / factor**2)
    end

    def area(sq_m, decimals = 2)
      "#{area_number(sq_m, decimals)} #{area_name}"
    end

    # --- typed

    # A typed length in metres, or nil. 12.5 is in the units of the model; 12.5m, 40', 40ft
    # and 500mm say their own.
    def read(text)
      found = text.to_s.strip.match(LENGTH)
      value = found && SurveyMath.number(found[1])
      value && value * (LENGTHS[found[2] && found[2].downcase] || factor)
    end

    def read_area(text)
      found = text.to_s.strip.match(AREA)
      value = found && SurveyMath.number(found[1])
      return nil unless value
      value * case found[2].to_s.downcase
              when '' then factor**2
              when 'ha' then 10_000.0
              when /\Aac/ then 43_560.0 * FOOT**2
              when /f/ then FOOT**2
              else 1.0
              end
    end

    # --- the choice

    def state
      drawn = model.get_attribute(Builder::DICT, 'units_drawn')
      { 'choice' => choice, 'now' => unit, 'length' => name, 'area' => area_name, 'factor' => factor, 'stale' => !drawn.nil? && drawn != unit }
    end
  end

  module Actions
    module_function

    FOLDS = %w[sides label style].freeze # parts of the window that can be closed

    # How a part of the window was left, for next time.
    def remember(p)
      Sketchup.write_default('SiteSurveyTools', "open_#{p['name']}", p['on'] == true) if FOLDS.include?(p['name'])
      { 'quiet' => true }
    end

    def folds
      FOLDS.map { |k| [k, Sketchup.read_default('SiteSurveyTools', "open_#{k}", false) == true] }.to_h
    end

    # Writes all bearings, lengths and areas in the units that are chosen.
    def set_units(p)
      raise ArgumentError, 'Choose units from the list' unless Units::CHOICES.include?(p['units'])
      Builder.step_out
      Sketchup.active_model.select_tool(nil)
      lines = Looks.with_lots(Sketchup.active_model.entities.to_a).select { |g| Looks.line?(g) } # rubocop:disable SketchupSuggestions/ModelEntities
      Builder.operation('Units') do
        Sketchup.active_model.set_attribute(Builder::DICT, 'units', p['units'])
        Sketchup.active_model.set_attribute(Builder::DICT, 'units_drawn', Units.unit)
        lines.each { |g| Looks.redraw_line(g, Looks.of(g)) }
      end
      told = Units.feet? ? 'Lengths are in feet and areas in square feet now.' : 'Lengths are in metres and areas in square metres now.'
      { 'message' => "#{told} Heights and coordinates stay in metres.", 'context' => context }
    end
  end
end
