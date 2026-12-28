# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # The lots in words, and as files for other programs.
  module Documents
    module_function

    # --- technical description

    def describe(plot, corners = false)
      sides = Plots.sides(plot)
      return "#{title(plot)}\nThis line is open, so it has no area.\n#{courses(sides, corners, false).join("\n")}" unless plot['closed']
      "#{title(plot)}\n#{(["Beginning at corner 1#{place(sides[0]['at'], corners)};"] + courses(sides, corners, true)).join("\n")}\n" \
        "Containing an area of #{Units.area(plot['area'])}."
    end

    def title(plot)
      plot['name'].empty? ? 'LOT' : plot['name'].upcase
    end

    def courses(sides, corners, closed)
      sides.each_with_index.map do |s, i|
        way = s['radius'] ? "along a curve to the #{s['turn']}, radius #{Units.length(s['radius'])}, arc #{Units.length(s['arc'])}, chord #{s['bearing']}, #{Units.length(s['chord'])}," : "#{s['bearing']}, #{Units.length(s['chord'])}"
        last = closed && i == sides.size - 1
        "thence #{way} to corner #{s['to']}#{last ? ', the point of beginning.' : "#{place(s['end'], corners)};"}"
      end
    end

    def place(at, corners)
      corners ? format(' (N %.3f, E %.3f)', at[1], at[0]) : ''
    end

    # --- files

    HEADS = ['Lot', 'Area (sq.m)', 'Side', 'From corner', 'To corner', 'Bearing', 'Distance (m)', 'Radius (m)', 'Arc length (m)', 'Turn', 'Northing', 'Easting'].freeze

    # One row for each side, with the coordinates of the corner where it starts.
    def csv(plots)
      rows = plots.flat_map do |plot|
        Plots.sides(plot).each_with_index.map do |s, i|
          [plot['name'], plot['area'] ? format('%.3f', plot['area']) : '', i + 1, s['from'], s['to'], s['bearing'], format('%.3f', s['chord']),
           s['radius'] ? format('%.3f', s['radius']) : '', s['arc'] ? format('%.3f', s['arc']) : '', s['turn'].to_s, format('%.3f', s['at'][1]), format('%.3f', s['at'][0])]
        end
      end
      # The mark in front lets Excel read degree signs.
      "\uFEFF" + ([HEADS] + rows).map { |row| row.map { |v| cell(v) }.join(',') }.join("\r\n") + "\r\n"
    end

    # A name like =1+1 is text, not a formula.
    def cell(value)
      text = value.to_s
      text = "'#{text}" if text =~ /\A[=+@\t]/ || (text =~ /\A-/ && SurveyMath.number(text).nil?)
      text =~ /[",\r\n]/ ? "\"#{text.gsub('"', '""')}\"" : text
    end

    # Closed outlines with true curves, and the names, in metres. The oldest kind of DXF:
    # every CAD program reads it.
    def dxf(plots)
      high = [plots.map { |p| p['area'] ? Math.sqrt(p['area']) / 15.0 : 1.0 }.min, 0.2].max
      list = [[0, 'SECTION'], [2, 'HEADER'], [9, '$ACADVER'], [1, 'AC1009'], [0, 'ENDSEC'],
              [0, 'SECTION'], [2, 'TABLES'], [0, 'TABLE'], [2, 'LAYER'], [70, 2], *layer('LOTS', 1), *layer('LOT_NAMES', 7), [0, 'ENDTAB'], [0, 'ENDSEC'],
              [0, 'SECTION'], [2, 'ENTITIES']]
      plots.each do |p|
        list += [[0, 'POLYLINE'], [8, 'LOTS'], [66, 1], [10, 0.0], [20, 0.0], [30, 0.0], [70, p['closed'] ? 1 : 0]]
        p['points'].each_with_index { |q, i| list += [[0, 'VERTEX'], [8, 'LOTS'], [10, q[0]], [20, q[1]], [30, 0.0], [42, p['bulges'][i] || 0.0]] }
        list += [[0, 'SEQEND'], [8, 'LOTS']]
        next unless p['closed']
        middle = Builder.centroid(SurveyMath.outline(p['points'], p['bulges'], true))
        [[p['name'], 0.8], [format('%.2f sq.m', p['area']), -0.8]].each { |t, k| list += text(t, [middle[0], middle[1] + high * k], high) }
      end
      (list + [[0, 'ENDSEC'], [0, 'EOF']]).map { |code, v| "#{code}\r\n#{v.is_a?(Float) ? format('%.6f', v) : v}\r\n" }.join
    end

    def layer(name, colour)
      [[0, 'LAYER'], [2, name], [70, 0], [62, colour], [6, 'CONTINUOUS']]
    end

    def text(words, at, high)
      plain = words.to_s.tr("\r\n", ' ').each_char.map { |c| c.ord < 128 ? c : format('\\U+%04X', c.ord) }.join
      [[0, 'TEXT'], [8, 'LOT_NAMES'], [10, at[0]], [20, at[1]], [30, 0.0], [40, high], [1, plain], [72, 1], [73, 2], [11, at[0]], [21, at[1]], [31, 0.0]]
    end
  end

  module Actions
    module_function

    # The text of what is selected, or of all lots.
    def describe_lots(p)
      plots = Plots.picked(false)
      { 'quiet' => true, 'described' => plots.map { |plot| Documents.describe(plot, p['corners'] == true) }.join("\n\n"), 'described_count' => plots.size }
    end

    def save_description(p)
      path = Plots.ask_file('Save the Technical Description', 'technical description.txt')
      return { 'quiet' => true } unless path
      Plots.write(path, "\uFEFF#{p['text'].to_s.gsub(/\r?\n/, "\r\n")}\r\n")
      { 'message' => "Saved #{File.basename(path)}." }
    end

    # as: 'csv' or 'dxf'
    def export_lots(p)
      as = p['as'] == 'dxf' ? 'dxf' : 'csv'
      plots = Plots.picked(false)
      path = Plots.ask_file(as == 'dxf' ? 'Save for CAD (DXF)' : 'Save for Excel (CSV)', "lots.#{as}")
      return { 'quiet' => true } unless path
      Plots.write(path, Documents.public_send(as, plots))
      { 'message' => "Saved #{plots.size} #{plots.size == 1 ? 'lot' : 'lots'} in #{File.basename(path)}. All sizes in the file are in metres." }
    end
  end
end
