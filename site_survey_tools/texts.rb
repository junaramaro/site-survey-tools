# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Where the texts of a property line or lot were put by hand. A line remembers it as
  # its attribute 'texts', so that they stay there whenever it is drawn again:
  #   side:   'a', 'b' its ends, 'along' the middle as a part of its length, and 'at'
  #           outside or inside with the usual gap, or 'off' metres outwards
  #   corner: 'p' its place and 'by' how far the number is from its usual place
  #   name:   'by'
  # Places are in metres within the group. 'i' and 'n' are the number of the side or
  # corner and how many there were.
  module Texts
    # Takes the place of the entities when only the places of texts are asked.
    class List
      attr_reader :all
      attr_accessor :of

      def initialize
        @all = []
      end

      def add(lines, at, size, angle)
        letters = lines.map(&:length).max
        @all << { of: @of, at: at, size: size, angle: angle, wide: letters * Builder::WIDE * size, high: size }
      end
    end

    module_function

    # Every scale has places of its own; until a text is moved there, those of the model.
    def attribute
      other = Looks.other_scale
      other ? "texts #{SurveyMath.plain(other)}" : 'texts'
    end

    def read(group)
      list = JSON.parse(group.get_attribute(Builder::DICT, attribute) || group.get_attribute(Builder::DICT, 'texts') || '[]')
      list.is_a?(Array) ? list.select { |t| t.is_a?(Hash) } : []
    rescue JSON::ParserError
      []
    end

    def write(group, list)
      return if list == read(group)
      # Of another scale also that there is none, or those of the model would count.
      list.empty? && attribute == 'texts' ? group.delete_attribute(Builder::DICT, 'texts') : group.set_attribute(Builder::DICT, attribute, JSON.generate(list))
    end

    # What was moved, for the outline as it is now: { sides: { i => text }, corners:
    # { i => text }, name: text }. A side is known by its ends, or else by its number
    # when there are as many as before. Others are forgotten.
    def match(list, points, closed)
      n = points.size
      ends = (0...(closed ? n : n - 1)).map { |i| [points[i], points[(i + 1) % n]] }
      { sides: pair(list.select { |t| t['of'] == 'side' }, ends, n) { |t, e| side_at(t, e) },
        corners: pair(list.select { |t| t['of'] == 'corner' }, points, n) { |t, p| same?(t['p'], p) && t },
        name: list.find { |t| t['of'] == 'name' } }
    end

    def pair(texts, places, count)
      found = {}
      left = texts.reject do |t|
        i = places.each_index.find { |k| !found.key?(k) && yield(t, places[k]) }
        found[i] = yield(t, places[i]) if i
        i
      end
      left.each { |t| found[t['i']] = t if t['n'] == count && t['i'].is_a?(Integer) && t['i'] < places.size && !found.key?(t['i']) }
      found
    end

    # The text of a side, also when that runs the other way now.
    def side_at(text, ends)
      return text if same?(text['a'], ends[0]) && same?(text['b'], ends[1])
      text.merge('along' => -text['along'].to_f) if same?(text['a'], ends[1]) && same?(text['b'], ends[0])
    end

    def same?(a, b)
      a.is_a?(Array) && (a[0] - b[0]).abs < 0.002 && (a[1] - b[1]).abs < 0.002
    end

    # The list again, with the places of now.
    def settled(found, points)
      n = points.size
      sides = found[:sides].sort.map { |i, t| t.merge('i' => i, 'n' => n, 'a' => points[i], 'b' => points[(i + 1) % n]) }
      corners = found[:corners].sort.map { |i, t| t.merge('i' => i, 'n' => n, 'p' => points[i]) }
      sides + corners + [found[:name]].compact
    end

    # The texts of a line as they are drawn: see List.
    def places(group)
      list = List.new
      Looks.redraw_line(group, Looks.of(group), list)
      list.all.group_by { |t| t[:of][:key] }.values
    end

    # Puts a text of a line somewhere: values as above, or nil for its usual place.
    def put(group, key, values)
      points = corners(group)
      found = match(read(group), points, group.get_attribute(Builder::DICT, 'closed'))
      kind, i = key
      if kind == 'name'
        found[:name] = values && values.merge('of' => 'name')
      else
        part = found[kind == 'side' ? :sides : :corners]
        values ? part[i] = values.merge('of' => kind) : part.delete(i)
      end
      write(group, settled(found, points))
      Looks.redraw_line(group, Looks.of(group))
    end

    def corners(group)
      JSON.parse(group.get_attribute(Builder::DICT, 'boundary'))['points'].map { |p| [p[0] / Builder::M, p[1] / Builder::M] }
    end
  end
end
