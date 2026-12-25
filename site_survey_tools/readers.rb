# encoding: UTF-8
# frozen_string_literal: true

# CSV and ASCII DXF readers. Pure Ruby.
module SiteSurveyTools
  module Readers
    X_NAMES = %w[x easting east e].freeze
    Y_NAMES = %w[y northing north n].freeze
    Z_NAMES = %w[z elevation elev el rl level height h].freeze

    # Column positions [x, y, z] for each fixed format.
    FORMATS = {
      'XYZ' => [0, 1, 2],
      'NEZ' => [1, 0, 2],
      'PXYZ' => [1, 2, 3],
      'PNEZ' => [2, 1, 3]
    }.freeze

    module_function

    def read_text(path)
      raw = File.open(path, 'rb', &:read)
      utf16 = { "\xFF\xFE".b => 'UTF-16LE', "\xFE\xFF".b => 'UTF-16BE' }[raw.byteslice(0, 2)]
      if utf16 # Excel's "Unicode Text"
        text = raw.byteslice(2..-1).force_encoding(utf16)
        return text.encode('UTF-8', invalid: :replace, undef: :replace)
      end
      text = raw.dup.force_encoding('UTF-8')
      unless text.valid_encoding?
        text = raw.force_encoding('Windows-1252').encode('UTF-8', invalid: :replace, undef: :replace)
      end
      text.sub(/\A\uFEFF/, '')
    end

    # Splits a delimited line. A quote only starts a quoted field at the beginning
    # of that field, so seconds marks inside bearings (N 45°30'15" E) survive.
    def split_line(line, delim)
      return line.strip.split(/\s+/) if delim == ' '
      fields = []
      rest = line
      loop do
        if (m = rest.match(/\A\s*"((?:[^"]|"")*)"\s*(?=#{Regexp.escape(delim)}|\z)/))
          fields << m[1].gsub('""', '"').strip
          rest = m.post_match
        else
          cut = rest.index(delim) || rest.length
          fields << rest[0...cut].strip
          rest = rest[cut..-1]
        end
        break if rest.empty?
        rest = rest[1..-1]
      end
      fields
    end

    def rows(text)
      # "#" starts a comment, except as the name of the first column ("#,X,Y,Z").
      lines = text.split(/\r\n|\n|\r/).reject { |l| l =~ /\A\s*(#(?!\s*[,;\t])|\z)/ }
      return [] if lines.empty?
      sample = lines.first(5)
      # Semicolons and tabs first: such files often use a decimal comma.
      delim = [';', "\t", ','].find { |d| sample.all? { |l| l.include?(d) } } ||
              [',', "\t", ';'].find { |d| sample.any? { |l| l.include?(d) } } || ' '
      cells = lines.map { |l| split_line(l, delim) }
      return cells unless delim == ';'
      cells.map { |row| row.map { |c| c =~ /\A[-+]?\d+,\d+\z/ ? c.tr(',', '.') : c } }
    end

    def clean_header(cell)
      cell.to_s.downcase.sub(/\(.*\)|\[.*\]/, '').gsub(/[^a-z]/, '')
    end

    # Returns { 'points' => [[x, y, z]], 'format' => String, 'skipped' => Integer }
    # in the file's own units.
    def points_from_csv(text, format = 'auto')
      data = rows(text)
      raise ArgumentError, 'The file is empty' if data.empty?
      header = data.first.map { |c| clean_header(c) }
      cols = nil
      used = format
      if format == 'auto'
        x = header.index { |h| X_NAMES.include?(h) }
        y = header.index { |h| Y_NAMES.include?(h) }
        z = header.index { |h| Z_NAMES.include?(h) }
        if x && y && z
          cols = [x, y, z]
          used = 'header names'
        else
          first = data.find { |r| r.size >= 3 && SurveyMath.number(r[1]) && SurveyMath.number(r[2]) }
          used = first && first.size >= 4 && SurveyMath.number(first[3]) ? 'PNEZ' : 'XYZ'
        end
      end
      cols ||= FORMATS[used]
      raise ArgumentError, "Unknown column format: #{format}" unless cols

      points = []
      skipped = 0
      data.each_with_index do |r, row|
        values = cols.map { |i| SurveyMath.number(r[i]) }
        if values.all?
          points << values
        elsif row > 0 # a first row without numbers is the header
          skipped += 1
        end
      end
      raise ArgumentError, 'No X, Y, Z rows found. Check the column format.' if points.empty?
      { 'points' => points, 'format' => used, 'skipped' => skipped }
    end

    BEARING_NAMES = %w[bearing bearings azimuth azimuths brg direction].freeze
    DISTANCE_NAMES = %w[distance distances dist length chord chordlength].freeze
    HEADER_ROWS = 15 # titles and notes may come first

    # A property CSV holds either courses or corner coordinates.
    # Returns { 'kind' => 'courses', 'courses' => [...], 'skipped' => Integer } or
    #         { 'kind' => 'coords', 'points' => [[e, n]] }
    def boundary_from_csv(text)
      if text.start_with?('PK') || text.start_with?("\u00D0\u00CF")
        raise ArgumentError, 'This is an Excel workbook. In Excel, use Save As and choose CSV, then load that file.'
      end
      data = rows(text).reject { |row| row.all? { |c| c.to_s.strip.empty? } }
      raise ArgumentError, 'The file is empty' if data.empty?
      names = data.first(HEADER_ROWS).map { |row| row.map { |c| clean_header(c) } }
      has = ->(row, *lists) { lists.all? { |list| row.any? { |h| list.include?(h) } } }
      at = names.index { |row| has.call(row, BEARING_NAMES, DISTANCE_NAMES) }
      return courses_below(names[at], data.drop(at + 1)) if at
      at = names.index { |row| has.call(row, X_NAMES + %w[eastings], Y_NAMES + %w[northings]) }
      return corners_below(names[at], data.drop(at + 1)) if at
      raise ArgumentError, 'No Distance column found' if has.call(names[0], BEARING_NAMES)
      courses_without_names(data)
    end

    def courses_below(header, data)
      col = ->(*list) { header.index { |h| list.include?(h) } }
      b = col.call(*BEARING_NAMES)
      d = col.call(*DISTANCE_NAMES)
      t, r, s, m = [%w[type course], %w[radius r], %w[side turn lr], %w[measure curveby by]].map { |l| col.call(*l) }
      # A row without bearing, radius and length is a note. Without a length only, it
      # stays, so that the gap shows.
      kept = data.reject { |row| [b, r].compact.all? { |i| row[i].to_s.strip.empty? } }
      raise ArgumentError, 'There are no courses below the column names' if kept.empty?
      courses = kept.map { |row| course(t && row[t], row[b], row[d], r && row[r], s && row[s], m && row[m]) }
      { 'kind' => 'courses', 'courses' => courses, 'skipped' => data.size - kept.size }
    end

    def corners_below(header, data)
      x = header.index { |h| (X_NAMES + %w[eastings]).include?(h) }
      y = header.index { |h| (Y_NAMES + %w[northings]).include?(h) }
      pts = data.map { |row| [SurveyMath.number(row[x]), SurveyMath.number(row[y])] }.select(&:all?)
      raise ArgumentError, 'Need at least 2 coordinate rows' if pts.size < 2
      { 'kind' => 'coords', 'points' => pts }
    end

    # No names: looks for a bearing like N 45 30 E with a length right after it, or
    # reads [type,] azimuth, distance [, radius, side, measure].
    def courses_without_names(data)
      quadrant = /\A\s*(?:DUE\s+)?[NS](?:ORTH|OUTH)?[\s.]*\d.*[EW](?:AST|EST)?[\s.]*\z/i
      found = data.map { |row| row.index { |c| c.to_s =~ quadrant } }
      place = found.compact.first
      if place
        first = found.index(place)
        # A row may also say N or East only.
        data = data.drop(first).select { |row| row[place].to_s =~ quadrant || row[place].to_s =~ /\A\s*(?:DUE\s+)?(?:N|S|E|W|NORTH|SOUTH|EAST|WEST)\s*\z/i || row[0].to_s =~ TYPED }
      else
        # Point numbers 1, 2, 3... would otherwise pass for azimuths.
        counted = data.size > 1 && data.each_with_index.all? { |row, i| row[0] == (data[0][0].to_i + i).to_s && row[2] }
        place = data[0][0].to_s =~ TYPED ? 1 : 0
        raise ArgumentError, unclear(data) if counted || !azimuth?(data[0][place])
      end
      courses = data.map do |row|
        type = place > 0 && row[place - 1].to_s =~ TYPED ? row[place - 1] : nil
        course(type, *(0..4).map { |k| row[place + k] })
      end
      { 'kind' => 'courses', 'courses' => courses, 'skipped' => 0 }
    end

    TYPED = /\A\s*(line|curve|tie)\s*\z/i.freeze

    def azimuth?(cell)
      SurveyMath.parse_bearing(cell)
      true
    rescue ArgumentError
      false
    end

    def unclear(data)
      seen = data[0].reject { |c| c.to_s.strip.empty? }.first(4).join(', ')
      "This file does not say what its columns are. It starts with: #{seen[0, 60]}\n" \
        "Put a header row of column names above the data: Bearing, Distance or Point, Northing, Easting."
    end

    # Corners as courses, for the table. The last one goes back to the first.
    def courses_of(points)
      points = points[0...-1] if points.size > 3 && SurveyMath.distance(points[0], points[-1]) < 0.001
      points.each_index.map do |i|
        a = points[i]
        b = points[(i + 1) % points.size]
        course('line', SurveyMath.format_bearing(SurveyMath.azimuth(a, b), 2), format('%.4f', SurveyMath.distance(a, b)), nil, nil)
      end
    end

    def course(type, bearing, dist, radius, side, measure = nil)
      type = type.to_s.strip.downcase
      type = radius.to_s.strip.empty? ? 'line' : 'curve' if type.empty?
      # The dialog's list only knows the full words.
      type = { 'c' => 'curve', 'a' => 'curve', 't' => 'tie', 'l' => 'line' }[type[0]] || type
      { 'type' => type, 'bearing' => bearing.to_s, 'distance' => dist.to_s,
        'radius' => radius.to_s, 'side' => side.to_s.strip.empty? ? 'R' : side.to_s.strip[0].upcase,
        'measure' => SurveyMath.curve_measure(measure) }
    end

    # --- DXF -----------------------------------------------------------------

    CURVES = %w[ARC CIRCLE ELLIPSE SPLINE].freeze # listed without points: not converted

    # Returns a list of { 'type', 'layer', 'points' => [[x,y,z]], 'bulges', 'closed' }.
    def dxf_entities(text)
      raise ArgumentError, 'Binary DXF is not supported. Save as ASCII DXF.' if text.start_with?('AutoCAD Binary DXF')
      lines = text.split(/\r\n|\n|\r/)
      pairs = []
      i = 0
      while i + 1 < lines.size
        pairs << [lines[i].strip.to_i, lines[i + 1].strip]
        i += 2
      end

      raw = []
      in_entities = false
      current = nil
      pairs.each_with_index do |(code, value), k|
        if code == 2 && value == 'ENTITIES' && k > 0 && pairs[k - 1] == [0, 'SECTION']
          in_entities = true
          next
        end
        next unless in_entities
        if code == 0
          raw << current if current
          current = nil
          break if value == 'ENDSEC'
          current = { type: value, codes: [] }
        elsif current
          current[:codes] << [code, value]
        end
      end
      raw << current if current
      raise ArgumentError, 'No ENTITIES section found. Is this a DXF file?' unless in_entities
      convert_dxf(raw)
    end

    def convert_dxf(raw)
      out = []
      poly = nil
      raw.each do |e|
        codes = e[:codes]
        get = lambda do |c|
          pair = codes.find { |k, _| k == c }
          pair ? pair[1].to_f : 0.0
        end
        layer_pair = codes.find { |k, _| k == 8 }
        layer = layer_pair ? layer_pair[1] : '0'
        flags = get.call(70).to_i
        next if get.call(67).to_i == 1 # paper space: title blocks and sheets

        case e[:type]
        when 'POINT', 'INSERT'
          out << entity(e[:type], layer, [[get.call(10), get.call(20), get.call(30)]])
        when 'LINE'
          out << entity('LINE', layer, [[get.call(10), get.call(20), get.call(30)],
                                        [get.call(11), get.call(21), get.call(31)]])
        when '3DFACE'
          pts = (0..3).map { |n| [get.call(10 + n), get.call(20 + n), get.call(30 + n)] }.uniq
          out << entity('3DFACE', layer, pts, nil, true)
        when 'LWPOLYLINE'
          z = get.call(38)
          pts = []
          bulges = []
          codes.each do |k, v|
            if k == 10
              pts << [v.to_f, 0.0, z]
              bulges << 0.0
            elsif k == 20 && !pts.empty?
              pts.last[1] = v.to_f
            elsif k == 42 && !bulges.empty?
              bulges[-1] = v.to_f
            end
          end
          out << entity('POLYLINE', layer, pts, bulges, flags & 1 == 1) unless pts.empty?
        when 'POLYLINE'
          # Skip meshes (16, 64); bit 8 marks a 3D polyline.
          poly = flags & 80 == 0 ? entity('POLYLINE', layer, [], [], flags & 1 == 1) : nil
          if poly
            poly['elevation'] = get.call(30)
            poly['is3d'] = flags & 8 == 8
          end
        when 'VERTEX'
          next unless poly
          next if flags & 16 == 16 # spline control point
          z = poly['is3d'] ? get.call(30) : poly['elevation']
          poly['points'] << [get.call(10), get.call(20), z]
          poly['bulges'] << get.call(42)
        when 'SEQEND'
          out << poly if poly && !poly['points'].empty?
          poly = nil
        when *CURVES
          out << entity(e[:type], layer, [])
        end
      end
      out
    end

    def entity(type, layer, points, bulges = nil, closed = false)
      { 'type' => type, 'layer' => layer, 'points' => points,
        'bulges' => bulges || Array.new(points.size, 0.0), 'closed' => closed }
    end

    # Names of other drawings (external references) that the DXF only links to.
    # Their contents are not in the file.
    def missing_xrefs(text)
      from = text.index(/^\s*2\s*[\r\n]+BLOCKS\s*$/)
      return [] unless from
      blocks = text[from...(text.index(/^\s*2\s*[\r\n]+ENTITIES\s*$/) || text.length)]
      blocks.split(/^\s*0\s*[\r\n]+BLOCK\s*[\r\n]+/).drop(1).map do |block|
        codes = block.split(/\r\n|\n|\r/).each_slice(2).take_while { |code, _| code.strip != '0' }
        find = ->(c) { (codes.find { |code, _| code.strip == c } || [])[1].to_s.strip }
        find.call('2') if find.call('70').to_i & 4 == 4
      end.compact.uniq
    end

    def xref_note(text)
      names = missing_xrefs(text)
      return nil if names.empty?
      "This DXF links to other drawings that are not inside it:\n- #{names.join("\n- ")}\n" \
        'If the survey is in one of those, open that drawing and export it instead.'
    end

    # Lowest and highest value per layer, widest range first.
    def heights_by_layer(entities, factor)
      zs = Hash.new { |h, k| h[k] = [] }
      entities.each { |e| e['points'].each { |p| zs[e['layer']] << p[2] * factor if p[2].abs >= 1e-9 } }
      zs.reject { |_, v| v.empty? }.map { |layer, v| [layer, v.min, v.max, v.size] }
        .sort_by { |_, low, high, _| -[low.abs, high.abs].max }.first(6)
        .map { |layer, low, high, n| format('- %s: %.2f to %.2f m (%d points)', layer, low, high, n) }.join("\n")
    end

    # A warning about curves that could not be used, or nil.
    def skipped_note(entities)
      found = entities.map { |e| e['type'] }.select { |t| CURVES.include?(t) }
      return nil if found.empty?
      list = found.uniq.map { |t| "#{found.count(t)} #{t}" }.join(', ')
      "Warning: not read from the DXF: #{list}. Convert them to polylines in CAD first."
    end

    def filter_layer(entities, filter)
      f = filter.to_s.strip.downcase
      return entities if f.empty?
      found = entities.select { |e| e['layer'].downcase.include?(f) }
      if found.empty?
        names = entities.map { |e| e['layer'] }.uniq.first(20).join(', ')
        raise ArgumentError, "No layer matches '#{filter}'. Layers in file: #{names}"
      end
      found
    end
  end
end
