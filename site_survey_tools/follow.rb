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
        return nil unless lot
        plan = Builder.subdivision_of(lot)['plan'] unless link['index']
        shape = plan ? JSON.generate({ 'points' => plan['points'].map { |p| [p[0] * Builder::M, p[1] * Builder::M, plan['z']] }, 'bulges' => plan['bulges'] }) : lot.get_attribute(Builder::DICT, 'boundary')
        return { 'place' => Builder.world_of(lot), 'shape' => shape, 'name' => link['index'] ? lot.name : 'the subdivision' }
      end
      line = model.find_entity_by_persistent_id(link['pid'])
      return nil unless line && line.valid? && Looks.line?(line) && line.get_attribute(Builder::DICT, 'closed')
      { 'place' => Builder.world_of(line), 'shape' => line.get_attribute(Builder::DICT, 'boundary'), 'name' => line.name }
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
      shaped = line['shape'] != link['shape']
      return nil unless moved || alone || shaped
      -> { catch_up(ground, link, line, alone ? line['place'].inverse * now : between, shaped) }
    end

    def catch_up(ground, link, line, between, shaped)
      target = line['place'] * between
      ground.transformation = target unless close?(target.to_a, ground.transformation.to_a)
      reshape(ground, line['shape'], between) if shaped
      write(ground, link.merge('line' => line['place'].to_a, 'between' => between.to_a, 'shape' => line['shape']))
    end

    def reshape(ground, shape, between)
      outline = JSON.parse(shape)
      back = between.inverse
      corners = outline['points'].map do |p|
        q = Geom::Point3d.new(*p).transform(back)
        [q.x.to_f / Builder::M, q.y.to_f / Builder::M]
      end
      Builder.render_topo(ground, TopoEdit.reshape(Builder.topo_data(ground), corners, outline['bulges']))
    rescue ArgumentError => e # an outline the ground cannot take: leave it as it is
      Sketchup.status_text = "#{ground.name} could not follow: #{e.message}"
    end

    # Matrices, in inches.
    def close?(a, b)
      a.zip(b).all? { |x, y| (x - y).abs < 1e-4 }
    end
  end
end
