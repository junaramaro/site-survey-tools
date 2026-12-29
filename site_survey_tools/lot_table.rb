# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # A table of lots in the drawing. It is a group of its own that knows its lots, and is
  # written again when they change, wherever it was moved to.
  module LotTable
    MOST_ROWS = 400

    module_function

    def table?(entity)
      entity.is_a?(Sketchup::Group) && entity.get_attribute(Builder::DICT, 'kind') == 'lot_table'
    end

    # Numbers of what a table is about: subdivisions as a whole, so that new lots come
    # along, and property lines.
    def sources
      list = Looks.targets('lines', 'selected')
      list = Plots.all if Plots.seen(list, true).empty?
      Plots.seen(list, true).map { |g| (Builder.lot_data(g) && Builder.around(g) || g).persistent_id }.uniq
    end

    def plots(pids)
      groups = pids.map { |pid| Plots.find(pid) }.compact
      Plots.seen(Looks.with_lots(groups).select { |g| Looks.line?(g) }, true).map { |g| Plots.of(g) }
    end

    # A table looks like its lots; the first one counts.
    def look_of(pid)
      line = Plots.find(pid)
      line ? Looks.of(line) : Looks.current
    end

    # An area the way the style of the lots writes it, always with its units.
    def area(sq_m, look)
      Builder.area_text(sq_m, look['area_as'] == 'none' ? nil : look['area_as'])
    end

    # Rows of cells; :line above a lot, :total above the sum.
    def rows(plots, sides, look)
      heads = sides ? ['LOT', 'CORNERS', 'BEARING', 'DISTANCE', 'AREA'] : %w[LOT AREA]
      body = plots.flat_map do |plot|
        next [[:line, plot['name'], area(plot['area'], look)]] unless sides
        Plots.sides(plot).each_with_index.map do |s, i|
          long = s['radius'] ? "#{Units.length(s['arc'])}  R=#{Units.number(s['radius'])}" : Units.length(s['chord'])
          [i.zero? ? :line : nil, i.zero? ? plot['name'] : '', "#{s['from']} - #{s['to']}", s['bearing'], long, i.zero? ? area(plot['area'], look) : '']
        end
      end
      sum = plots.inject(0.0) { |all, plot| all + plot['area'] }
      last = plots.size > 1 ? [[:line, 'TOTAL', *([''] * (heads.size - 2)), area(sum, look)]] : []
      raise ArgumentError, "That is a table of #{body.size} rows, too long to read. Select fewer lots, or leave out the bearings." if body.size > MOST_ROWS
      [[:line, *heads]] + body + last
    end

    # The table as it should be now. Written again only when this changes.
    def wanted(pids, sides)
      list = plots(pids)
      look = list.empty? ? Looks.current : look_of(list[0]['pid'])
      [rows(list, sides, look), look.select { |k, _| SHOWN.include?(k) }, size(look, list[0])]
    end

    SHOWN = %w[font bold text_color line_color text_tag].freeze

    # Height of the letters in metres. Automatic is that of the texts of the lot.
    def size(look, plot = nil)
      high = SurveyMath.field(Looks.in_metres(look)['text_height'], 'Text height', 0.0)
      return high if high > 0
      plot ? Builder.usual_height(SurveyMath.perimeter(plot['points'], plot['bulges'], plot['closed'])) : 0.5
    end

    # Belongs inside an operation. The top left corner of the table is the origin of
    # its group.
    def draw(group, pids, sides)
      now = wanted(pids, sides)
      list, shown, high = now
      look = Looks::DEFAULTS.merge(shown).merge('text_style' => 'flat')
      wide = (1...list[0].size).map { |c| (list.map { |row| row[c].to_s.size }.max * Builder::WIDE_CAPITALS + 2.2) * high }
      step = high * 2.0
      group.entities.clear!
      ents = group.entities
      paint = Looks.paint(look['line_color'])
      at = ->(x, y) { Geom::Point3d.new(x * Builder::M, y * Builder::M, 0) }
      rule = ->(a, b) { ents.add_line(a, b).tap { |e| e && e.material = paint } }
      total = wide.inject(0.0, :+)
      list.each_with_index do |row, r|
        rule.call(at.call(0, -r * step), at.call(total, -r * step)) if row[0]
        x = 0.0
        row.drop(1).each_with_index do |words, c|
          Builder.add_label(ents, words.to_s, at.call(x + wide[c] / 2.0, -(r + 0.5) * step), high, 0.0, look.merge('bold' => look['bold'] || r.zero?)) unless words.to_s.strip.empty?
          x += wide[c]
        end
      end
      bottom = -list.size * step
      rule.call(at.call(0, bottom), at.call(total, bottom))
      wide.inject([0.0]) { |xs, w| xs << xs.last + w }.each { |x| rule.call(at.call(x, 0), at.call(x, bottom)) }
      group.name = 'Lot Table'
      group.layer = Looks.tag(look, 'text_tag')
      { 'kind' => 'lot_table', 'of' => JSON.generate(pids), 'sides' => sides, 'made' => JSON.generate(now) }.each { |k, v| group.set_attribute(Builder::DICT, k, v) }
      group
    end

    # What has to be done for a table after a change, or nil. One whose lots are all gone
    # stays as it is.
    def job_for(group)
      pids = JSON.parse(group.get_attribute(Builder::DICT, 'of'))
      sides = group.get_attribute(Builder::DICT, 'sides') == true
      return if plots(pids).empty? || JSON.generate(wanted(pids, sides)) == group.get_attribute(Builder::DICT, 'made')
      -> { draw(group.make_unique, pids, sides) }
    rescue ArgumentError # too many rows now: it stays as it was
      nil
    end
  end

  module Actions
    module_function

    def place_table(p)
      pids = LotTable.sources
      Builder.leave_groups
      raise ArgumentError, 'There are no lots yet. Draw a lot first.' if pids.empty?
      LotTable.wanted(pids, p['sides'] == true) # refused before the click
      Tools.choose(Tools::PlaceTable.new(pids, p['sides'] == true))
      { 'quiet' => true }
    end
  end
end
