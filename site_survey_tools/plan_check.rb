# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Looks over the plan for what is easily missed.
  module PlanCheck
    SHORT = 0.05 # metres; a side this short is mostly a click too many
    MOST = 100   # findings that are listed

    module_function

    # [{ 'text' =>, 'pids' => what to show }, ...]
    def findings
      groups = Plots.seen(Plots.all, false)
      raise ArgumentError, 'There are no lots yet. Draw a lot first.' if groups.empty?
      plots = groups.map { |g| Plots.of(g) }
      (open_lines(plots) + holes + overlaps(plots.select { |p| p['closed'] }) + names(plots) + short_sides(plots) + turned(groups)).first(MOST)
    end

    def found(text, *pids)
      { 'text' => text, 'pids' => pids }
    end

    def open_lines(plots)
      plots.reject { |p| p['closed'] }.map { |p| found("#{p['name']} is open: a side is missing, so it has no area.", p['pid']) }
    end

    # Lots that were deleted by hand, and areas that do not add up.
    def holes
      Sketchup.active_model.entities.grep(Sketchup::Group).select { |g| Builder.subdivision_box(g) && !g.hidden? }.flat_map do |box| # rubocop:disable SketchupSuggestions/ModelEntities
        text = box.get_attribute(Builder::DICT, 'plan')
        next [] unless text
        plan = JSON.parse(text)
        there = Builder.lots_in(box).map { |l| Builder.lot_data(l)['index'] }
        gone = Slices.numbers(plan) - there
        list = gone.empty? ? [] : [found("#{gone.size == 1 ? 'A lot was' : "#{gone.size} lots were"} deleted by hand, and that land belongs to no lot now.", box.persistent_id)]
        list + sums(box, plan, gone)
      end
    end

    def sums(box, plan, gone)
      whole = SurveyMath.signed_area(plan['points'], plan['bulges']).abs
      lots = Slices.evaluate(plan)[0].values.inject(0.0) { |s, l| s + l['area'] }
      out = Slices.outs(plan).map { |id| Slices.left_out(plan, id) }.compact.inject(0.0) { |s, l| s + l['area'] }
      return [] if !gone.empty? || (whole - lots - out).abs < [whole * 1e-5, 0.02].max
      [found("The lots add up to #{Units.area(lots + out)}, but the land is #{Units.area(whole)}.", box.persistent_id)]
    rescue ArgumentError => e
      [found("This subdivision cannot be worked out: #{e.message}", box.persistent_id)]
    end

    # Lots on top of each other. Sharing a side is fine.
    def overlaps(plots)
      boxed = plots.map do |p|
        ring = SurveyMath.outline(p['points'], p['bulges'], true)
        [p, ring, ring.map(&:first).minmax, ring.map(&:last).minmax]
      end
      boxed.combination(2).select { |a, b| near?(a, b) && over?(a[1], b[1]) }.map do |a, b|
        found("#{a[0]['name']} and #{b[0]['name']} lie over each other.", a[0]['pid'], b[0]['pid'])
      end
    end

    EDGE = 0.02 # metres that lots may overlap by rounding

    def near?(a, b)
      [2, 3].all? { |k| a[k][0] < b[k][1] - EDGE && b[k][0] < a[k][1] - EDGE }
    end

    def over?(one, two)
      deep = lambda do |p, ring|
        Tin.inside?(p, ring) && ring.each_index.all? { |i| TopoEdit.to_segment(p[0], p[1], ring[i - 1], ring[i]) > EDGE }
      end
      [[one, two], [two, one]].any? do |a, b|
        a.each_index.any? { |i| deep.call(a[i], b) || deep.call([(a[i - 1][0] + a[i][0]) / 2.0, (a[i - 1][1] + a[i][1]) / 2.0], b) } ||
          deep.call(Builder.roomiest(a, [0.0] * a.size, 1.0)[0], b)
      end || through?(one, two)
    end

    # Sides that cross well inside both of them, as in a plus sign.
    def through?(one, two)
      one.each_index.any? do |i|
        two.each_index.any? do |j|
          a, b, c, d = one[i - 1], one[i], two[j - 1], two[j]
          Setbacks.cross?(a, b, c, d) && [[a, c, d], [b, c, d], [c, a, b], [d, a, b]].all? { |p, q, r| TopoEdit.to_segment(p[0], p[1], q, r) > EDGE }
        end
      end
    end

    def names(plots)
      plain = plots.select { |p| p['closed'] && (p['name'].strip.empty? || p['name'] == 'Property Line') }
      twice = (plots - plain).select { |p| p['closed'] }.group_by { |p| p['name'].strip.downcase }.values.select { |list| list.size > 1 }
      list = twice.map { |same| found("#{same.size} lots have the name #{same[0]['name']}.", *same.map { |p| p['pid'] }) }
      list << found("#{plain.size == 1 ? 'One lot has' : "#{plain.size} lots have"} no name of its own yet.", *plain.map { |p| p['pid'] }) unless plain.empty?
      list
    end

    def short_sides(plots)
      plots.flat_map do |p|
        Plots.sides(p).select { |s| s['chord'] < SHORT }.map { |s| found("Side #{s['from']} of #{p['name']} is only #{Units.length(s['chord'], 3)} long.", p['pid']) }
      end
    end

    # Texts that do not tell what the line is now.
    def turned(groups)
      groups.reject { |g| Builder.laid_right?(g) }.map { |g| found("The bearings written on #{g.name} are old: it was turned or resized.", g.persistent_id) }
    end
  end

  module Actions
    module_function

    def check_plan(_p)
      list = PlanCheck.findings
      { 'quiet' => true, 'findings' => list, 'checked' => Plots.seen(Plots.all, false).size }
    end

    # Selects what a finding is about, and shows it.
    def show_finding(p)
      found = (p['pids'] || []).map { |pid| Plots.find(pid) }.compact
      raise ArgumentError, 'That is not there any more. Check the plan again.' if found.empty?
      Builder.leave_groups
      tops = found.map { |g| Builder.lot_data(g) && Builder.around(g) || g }.uniq
      select_only(tops)
      Sketchup.active_model.active_view.zoom(tops)
      { 'quiet' => true }
    end
  end
end
