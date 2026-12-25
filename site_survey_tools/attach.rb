# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # What a coordinate label points at. A link has two parts, as SketchUp can lose
  # either: 'to' names corners of the element itself, so that the point follows when
  # it is stretched or moved inside its group; 'on' is the object at the top of the
  # model with its place, for objects that are drawn anew by their extension.
  module Attach
    TOUCH = 0.01 # inches
    ON_FACE = %i[PointInside PointOnVertex PointOnEdge].freeze

    module_function

    # The link for a picked point, or nil if there is nothing under it.
    def from_pick(input)
      return nil unless input.valid?
      path = input.instance_path ? input.instance_path.to_a : []
      found = link(input.position, holders(path), [input.vertex, input.edge, input.face, path.last])
      found || guide_at(input.position)
    end

    # Whether from_pick would find something, for while the mouse moves: it does not
    # read the ground, which takes long on a slow computer.
    def anything?(input)
      return false unless input.valid?
      path = input.instance_path ? input.instance_path.to_a : []
      top = holders(path).first
      return !note?(top) if top
      from_pick(input) ? true : false
    end

    # As from_pick, for a point that is known already: whatever surface is right under it.
    def from_point(point)
      up = Geom::Point3d.new(point.x, point.y, point.z + 0.2) # below the cross of a flat label
      hit, path = Builder.model.raytest([up, Geom::Vector3d.new(0, 0, -1)])
      return link(point, holders(path), [path.last]) if hit && close?(hit, point)
      guide_at(point)
    end

    def holders(path)
      path.select { |e| holder?(e) }
    end

    def holder?(entity)
      entity.is_a?(Sketchup::Group) || entity.is_a?(Sketchup::ComponentInstance)
    end

    def link(point, path, elements)
      top = path.first
      return nil if top && note?(top)
      inside = point.transform(place_of(path).inverse)
      to = nil
      elements.compact.each { |e| to ||= corners(e, inside) if e.valid? && at_home?(e, path) }
      return nil unless to || top
      owner = top && top.get_attribute(Builder::DICT, 'owner_pid') # contours belong to their ground
      top = Builder.model.find_entity_by_persistent_id(owner) if owner
      return nil if owner && !top
      return { 'on' => host_link(top, point) } if owner || ground?(top)
      { 'to' => to && to.merge('path' => path.map(&:persistent_id)), 'on' => top && host_link(top, point) }
    end

    def ground?(entity)
      entity.is_a?(Sketchup::Group) && entity.get_attribute(Builder::DICT, 'topo') ? true : false
    end

    def note?(entity)
      Labels.label?(entity) || Voids.note?(entity)
    end

    def host_link(top, point)
      out = { 'pid' => top.persistent_id, 'place' => top.transformation.to_a }
      out['ground'] = true if ground?(top) && on_surface?(top, point)
      out
    end

    def at_home?(element, path)
      home = home_of(element)
      path.empty? ? home.is_a?(Sketchup::Model) : home == path.last.definition
    end

    def home_of(element)
      element.parent
    end

    def place_of(path)
      path.inject(Geom::Transformation.new) { |all, e| all * e.transformation }
    end

    def close?(a, b)
      a.distance(b).to_f < TOUCH
    end

    # --- a point in terms of corners -------------------------------------------------

    # { 'v' => ids of one to three corners, 'w' => shares of the sides between them }
    def corners(element, point)
      case element
      when Sketchup::Vertex then close?(element.position, point) ? shares([element], []) : nil
      when Sketchup::Edge then on_edge(element, point)
      when Sketchup::Face then on_face(element, point)
      end
    end

    def shares(vertices, weights)
      { 'v' => vertices.map(&:persistent_id), 'w' => weights }
    end

    def on_edge(edge, point)
      a = edge.start.position
      side = arrow(a, edge.end.position)
      t = dot(arrow(a, point), side) / dot(side, side)
      return nil unless t > -1e-6 && t < 1 + 1e-6 && close?(along(a, [side], [t]), point)
      shares([edge.start, edge.end], [t])
    end

    def on_face(face, point)
      return nil unless ON_FACE.any? { |name| face.classify_point(point) == Sketchup::Face.const_get(name) }
      all = face.outer_loop.vertices
      a = all[0]
      b = all.max_by { |v| size(arrow(a.position, v.position)) }
      p = arrow(a.position, b.position)
      c = all.max_by { |v| size(cross(p, arrow(a.position, v.position))) }
      q = arrow(a.position, c.position)
      r = arrow(a.position, point)
      pp = dot(p, p)
      pq = dot(p, q)
      qq = dot(q, q)
      whole = pp * qq - pq * pq
      return nil if whole.abs < 1e-9
      weights = [(dot(r, p) * qq - dot(r, q) * pq) / whole, (dot(r, q) * pp - dot(r, p) * pq) / whole]
      close?(along(a.position, [p, q], weights), point) ? shares([a, b, c], weights) : nil
    end

    def arrow(a, b)
      [b.x.to_f - a.x.to_f, b.y.to_f - a.y.to_f, b.z.to_f - a.z.to_f]
    end

    def dot(a, b)
      a.zip(b).inject(0.0) { |sum, (x, y)| sum + x * y }
    end

    def cross(a, b)
      [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
    end

    def size(a)
      Math.sqrt(dot(a, a))
    end

    def along(from, sides, weights)
      xyz = [from.x.to_f, from.y.to_f, from.z.to_f]
      sides.zip(weights) { |side, w| 3.times { |i| xyz[i] += side[i] * w } }
      Geom::Point3d.new(*xyz)
    end

    # --- where it is now -------------------------------------------------------------

    # The point of the model that 'to' stands for now, or nil if the element is gone.
    def spot(to)
      return nil unless to
      return guide_spot(to) if to['g']
      found = to['v'].map { |id| Builder.model.find_entity_by_persistent_id(id) }
      return nil unless found.all? { |v| v.is_a?(Sketchup::Vertex) && v.valid? }
      path = path_to(found[0], to['path'])
      return nil unless path
      at = found.map(&:position)
      along(at[0], at.drop(1).map { |p| arrow(at[0], p) }, to['w']).transform(place_of(path))
    end

    # The groups around an element. They may have been grouped or exploded since; with
    # several copies to choose from, only one that was there before will do.
    def path_to(element, known)
      path = []
      home = home_of(element)
      until home.is_a?(Sketchup::Model)
        return nil unless home.is_a?(Sketchup::ComponentDefinition) && path.size < 50
        around = home.instances.select(&:valid?)
        one = around.find { |e| known.include?(e.persistent_id) } || (around.size == 1 && around[0])
        return nil unless one
        path.unshift(one)
        home = one.parent
      end
      path
    end

    # Guide points at the top of the model.
    def guide_at(point)
      found = Builder.model.entities.grep(Sketchup::ConstructionPoint).find { |e| close?(e.position, point) }
      found && { 'to' => { 'g' => found.persistent_id } }
    end

    def guide_spot(to)
      found = Builder.model.find_entity_by_persistent_id(to['g'])
      found.position if found.is_a?(Sketchup::ConstructionPoint) && found.valid? && found.parent.is_a?(Sketchup::Model)
    end

    def host_of(link)
      on = link['on']
      host = on && Builder.model.find_entity_by_persistent_id(on['pid'])
      host if host && host.valid? && holder?(host)
    end

    # --- ground ----------------------------------------------------------------------

    # Points on the surface of the ground, above or below the given ones; nil for those
    # beside it. All in one pass, since ground can have many triangles.
    def surface(ground, data, list)
      frame = ground.transformation
      back = frame.inverse
      flat = list.map { |p| p.transform(back) }
      found = heights(flat.map { |p| [p.x.to_f / Builder::M, p.y.to_f / Builder::M] }, data['points'], data['triangles'])
      flat.zip(found).map { |p, z| z && Geom::Point3d.new(p.x, p.y, z * Builder::M).transform(frame) }
    end

    def heights(places, points, triangles)
      order = places.each_index.sort_by { |i| places[i][0] }
      xs = order.map { |i| places[i][0] }
      found = [nil] * places.size
      triangles.each do |t|
        a, b, c = t.map { |i| points[i] }
        low, high = [a[0], b[0], c[0]].minmax
        k = (0...xs.size).bsearch { |i| xs[i] >= low - 1e-9 }
        while k && k < xs.size && xs[k] <= high + 1e-9
          found[order[k]] ||= height_in(places[order[k]], a, b, c)
          k += 1
        end
      end
      found
    end

    # Height of a triangle at a place, or nil beside it.
    def height_in(place, a, b, c)
      x, y = place
      whole = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
      return nil if whole.abs < 1e-12
      u = ((b[1] - c[1]) * (x - c[0]) + (c[0] - b[0]) * (y - c[1])) / whole
      v = ((c[1] - a[1]) * (x - c[0]) + (a[0] - c[0]) * (y - c[1])) / whole
      w = 1.0 - u - v
      [u, v, w].min >= -1e-6 ? u * a[2] + v * b[2] + w * c[2] : nil
    end

    def on_surface?(ground, point)
      now = surface(ground, Builder.topo_data(ground), [point])[0]
      now ? now.distance(point).to_f < Builder::M * 0.02 : false
    end
  end
end
