# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # A toposolid made from a property line or lot follows it. When the line moves,
  # the ground moves along; when its outline changes, the ground gets the new one
  # and keeps its heights. Ground that is moved by itself keeps its distance.
  #
  # The link is the 'follows' attribute of the toposolid:
  # { 'pid', or 'box' and 'index' of a lot, or 'box' alone for a whole subdivision,
  #   'line' => place of the line, 'between' => place of the ground seen from it,
  #   'shape' => outline it was last given }
  # Ground that was sliced with its lots also has 'family' (the same for all its
  # pieces), 'extent' (outline of them together), 'base' (height of the underside,
  # the same for all) and 'whole' (it was the ground of the whole subdivision).
  module Follow
    module_function

    def read(ground)
      text = ground.get_attribute(Builder::DICT, 'follows')
      text ? JSON.parse(text) : nil
    end

    def write(ground, link)
      ground.set_attribute(Builder::DICT, 'follows', JSON.generate(link))
    end

    def release(ground)
      ground.delete_attribute(Builder::DICT, 'follows')
    end

    # The next check gives the ground its outline again.
    def again(ground)
      link = read(ground)
      write(ground, link.merge('shape' => nil)) if link
    end

    # line: a property line, a lot, or the group of a subdivision.
    def link(ground, line)
      lot = Builder.lot_data(line)
      box = lot && Builder.around(line)
      target = { 'pid' => line.persistent_id }
      target = { 'box' => line.persistent_id } if Builder.subdivision_box(line)
      target = { 'box' => box.persistent_id, 'index' => lot['index'] } if box && Builder.subdivision_box(box)
      found = find(target)
      return unless found
      between = found['place'].inverse * ground.transformation
      write(ground, target.merge('line' => found['place'].to_a, 'between' => between.to_a, 'shape' => found['shape']))
    end

    # The line of a link as it is now: { 'place', 'shape', 'name' }, or nil.
    def find(link)
      model = Builder.model
      if link['box']
        box = model.find_entity_by_persistent_id(link['box'])
        return nil unless box && box.valid? && Builder.subdivision_box(box)
        lots = Builder.lots_in(box)
        lot = link['index'] ? lots.find { |l| Builder.lot_data(l)['index'] == link['index'] } : lots.first
        return left_out(link, lots.first) unless lot
        plan = Builder.subdivision_of(lot)['plan']
        keep = plan['options']['ground'] == false
        plan = nil if link['index']
        shape = plan ? JSON.generate({ 'points' => plan['points'].map { |p| [p[0] * Builder::M, p[1] * Builder::M, plan['z']] }, 'bulges' => plan['bulges'] }) : lot.get_attribute(Builder::DICT, 'boundary')
        return { 'place' => Builder.world_of(lot), 'shape' => shape, 'name' => link['index'] ? lot.name : 'the subdivision', 'keep' => keep }
      end
      line = model.find_entity_by_persistent_id(link['pid'])
      return nil unless line && line.valid? && Looks.line?(line) && line.get_attribute(Builder::DICT, 'closed')
      { 'place' => Builder.world_of(line), 'shape' => line.get_attribute(Builder::DICT, 'boundary'), 'name' => line.name }
    end

    # Ground of a lot that was left out, for a road or a park: it stays with the others.
    def left_out(link, other)
      plan = other && Builder.subdivision_of(other)['plan']
      return nil unless plan && Slices.outs(plan).include?(link['index'])
      land = Slices.left_out(plan, link['index'])
      return nil unless land
      shape = JSON.generate({ 'points' => land['points'].map { |p| [p[0] * Builder::M, p[1] * Builder::M, plan['z']] }, 'bulges' => land['bulges'] })
      { 'place' => Builder.world_of(other), 'shape' => shape, 'name' => 'land without a lot', 'keep' => plan['options']['ground'] == false }
    end

    # Lots of version 2 counted from 0, those of version 3 from 1.
    def renumber(box)
      Builder.model.entities.grep(Sketchup::Group).each do |ground|
        link = read(ground)
        write(ground, link.merge('index' => link['index'] + 1)) if link && link['index'] && link['box'] == box.persistent_id
      end
    end

    def name_of(ground)
      link = read(ground)
      found = link && find(link)
      found && found['name']
    end

    # What a toposolid needs to catch up with its line, as something to call; nil
    # if nothing changed.
    def job_for(ground)
      link = read(ground)
      return nil unless link
      line = find(link)
      return nil unless line
      now = ground.transformation
      between = Geom::Transformation.new(link['between'])
      moved = !close?(line['place'].to_a, link['line'])
      alone = !moved && !close?((line['place'] * between).to_a, now.to_a)
      shaped = line['shape'] != link['shape'] && !(link['index'] && line['keep'])
      return nil unless moved || alone || shaped
      -> { catch_up(ground, link, line, alone ? line['place'].inverse * now : between, shaped) }
    end

    def catch_up(ground, link, line, between, shaped)
      target = line['place'] * between
      ground.transformation = target unless close?(target.to_a, ground.transformation.to_a)
      reshape(ground, line['shape'], between, link['base']) if shaped
      write(ground, link.merge('line' => line['place'].to_a, 'between' => between.to_a, 'shape' => line['shape']))
    end

    def reshape(ground, shape, between, base = nil)
      Builder.render_topo(ground, shaped_data(Builder.topo_data(ground), shape, between, base))
    rescue ArgumentError => e # an outline the ground cannot take: leave it as it is
      Sketchup.status_text = "#{ground.name} could not follow: #{e.message}"
    end

    def shaped_data(data, shape, between, base = nil)
      outline = JSON.parse(shape)
      back = between.inverse
      corners = outline['points'].map do |p|
        q = Geom::Point3d.new(*p).transform(back)
        [q.x.to_f / Builder::M, q.y.to_f / Builder::M]
      end
      out = TopoEdit.reshape(data, corners, outline['bulges'])
      return out unless base
      # A slice leaves the underside where it was.
      depth = out['points'].map { |p| p[2] }.min - base
      depth > 0.05 ? out.merge('thickness' => depth) : out
    end

    # Height of the underside, before any cutting.
    def base_of(data)
      data['points'].map { |p| p[2] }.min - data['thickness']
    end

    # --- ground under lots that are sliced

    # [ground, link] of all ground that belongs to a subdivision.
    def grounds_of(box, original = nil)
      Builder.model.entities.grep(Sketchup::Group).map { |g| [g, read(g)] }.select do |_, link|
        link && (link['box'] == box.persistent_id || (original && link['pid'] == original))
      end
    end

    # Whether ground is sliced with the lots; nil if there is none. Unless chosen,
    # that of single lots is, and that of the whole subdivision is not.
    def sliced?(box, plan)
      links = grounds_of(box).map(&:last)
      return nil if links.empty?
      chosen = plan['options']['ground']
      chosen.nil? ? links.any? { |l| l['index'] } : chosen
    end

    # Called when a plan was drawn, in the same step: every lot on sliced ground gets
    # a piece of it. Trimming the pieces that were there is left to job_for.
    def share(box, plan)
      grounds_of(box, plan['original']).each { |g, l| link(g, box) if l['pid'] }
      return if plan['options']['ground'] == false
      lots = Builder.lots_in(box).map { |l| [Builder.lot_data(l)['index'], l] }.to_h
      all = grounds_of(box)
      all = all.select { |_, l| l['index'] } unless plan['options']['ground']
      taken = all.map { |_, l| l['index'] }
      all.group_by { |g, l| l['family'] || g.persistent_id }.each do |family, members|
        share_family(lots, family, members, taken, Slices.outs(plan))
      end
    end

    def share_family(lots, family, members, taken, outs = [])
      here, spare = members.partition { |_, l| lots[l['index']] || outs.include?(l['index']) }
      here.group_by { |_, l| l['index'] }.each_value { |same| spare += same.drop(1) }
      here = here.uniq { |_, l| l['index'] }
      whole = members.any? { |_, l| l['whole'] || !l['index'] }
      extent = members.map { |_, l| l['extent'] }.compact.first || members[0][1]['shape'] || find(members[0][1].merge('index' => nil))['shape']
      on = ([extent] + members.map { |_, l| l['shape'] }).compact.uniq
      need = lots.reject { |id, lot| taken.include?(id) || on.none? { |shape| covers?(shape, lot) } }
      return if need.empty? && (here.empty? || spare.empty?)
      sources = members.map { |g, l| [l['shape'], Builder.topo_data(g), g] }
      base = members.map { |_, l| l['base'] }.compact.first || base_of(sources[0][1])
      more = { 'family' => family, 'extent' => extent, 'base' => base, 'whole' => whole }
      need.each do |id, lot|
        source = sources.find { |shape, _, _| shape && covers?(shape, lot) } || sources[0]
        ground, old = spare.shift
        if ground
          link(ground, lot)
          again(ground)
        else
          ground = piece(source[2], source[1], lot, base)
          next unless ground
        end
        here << [ground, old]
        taken << id
      end
      spare.each { |g, _| erase(g) }
      here.each { |g, _| write(g, read(g).merge(more)) } if here.size > 1 || whole
    end

    # A copy of ground with the outline of a lot, or nil if it cannot have that.
    def piece(ground, data, lot, base)
      between = Builder.world_of(lot).inverse * ground.transformation
      shaped = shaped_data(data, lot.get_attribute(Builder::DICT, 'boundary'), between, base)
      made = Builder.model.entities.add_group
      made.transformation = ground.transformation
      made.name = ground.name
      made.layer = ground.layer
      Looks.store(made, Looks.of(ground)) if ground.get_attribute(Builder::DICT, 'look')
      Builder.render_topo(made, shaped)
      link(made, lot)
      made
    rescue ArgumentError => e
      Sketchup.status_text = "#{lot.name} got no ground: #{e.message}"
      nil
    end

    # Puts ground that was sliced together again, with the outline it had. line: the
    # property line that comes back when the subdivision goes. Only ground of the
    # whole subdivision is joined then.
    def join(box, line = nil, only_whole = false)
      grounds_of(box).group_by { |g, l| l['family'] || g.persistent_id }.each_value do |members|
        ground, old = members[0]
        whole = old['whole'] || !old['index']
        next if only_whole && !whole
        if old['family']
          members.drop(1).each { |g, _| erase(g) }
          reshape(ground, old['extent'], Geom::Transformation.new(old['between']), old['base'])
        end
        if line || (whole && !only_whole)
          link(ground, line || box)
        elsif old['family']
          write(ground, old.merge('shape' => old['extent']).reject { |k, _| %w[family extent base whole].include?(k) })
        end
      end
    end

    def erase(ground)
      own = Builder.contours_of(ground)
      own.erase! if own
      ground.erase!
    end

    # Whether a lot lies on ground with this outline: all its corners, and a place
    # in its middle.
    def covers?(shape, lot)
      ring, = ring_of(shape)
      _, points, bulges = ring_of(lot.get_attribute(Builder::DICT, 'boundary'))
      (points + [inner_point(points, bulges)]).each_with_index.all? do |p, i|
        Tin.inside?(p, ring) || (i < points.size && ring.each_with_index.any? { |c, k| TopoEdit.to_segment(p[0], p[1], ring[k - 1], c) < 0.05 })
      end
    end

    def ring_of(shape)
      outline = JSON.parse(shape)
      points = outline['points'].map { |p| [p[0].to_f / Builder::M, p[1].to_f / Builder::M] }
      [SurveyMath.outline(points, outline['bulges'], true), points, outline['bulges']]
    end

    def inner_point(points, bulges)
      low, high = points.map(&:last).minmax
      left, right = points.map(&:first).minmax
      y = low + (high - low) * 0.4871
      h, k = Slices.stretches([points, bulges], [left - 100.0, y], [right + 100.0, y]).max_by { |a, b| b[:t] - a[:t] }
      h ? [(h[:at][0] + k[:at][0]) / 2.0, y] : points[0]
    end

    # Matrices, in inches.
    def close?(a, b)
      a.zip(b).all? { |x, y| (x - y).abs < 1e-4 }
    end
  end
end
