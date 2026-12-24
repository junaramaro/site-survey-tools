# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Two norths, as in Revit. True north decides where the sun stands; project north
  # is what points up on the sheets. Both are angles in degrees, clockwise from the
  # green axis, and each has a scene: a view from the top with that north upwards.
  #
  # Bearings and coordinates are always counted from the green axis, since that is
  # the north of the survey.
  module North
    SCENES = { 'true' => 'True North', 'project' => 'Project North' }.freeze

    module_function

    def model
      Sketchup.active_model
    end

    def angle(which)
      return model.shadow_info['NorthAngle'].to_f % 360.0 if which == 'true'
      model.get_attribute(Builder::DICT, 'project_north').to_f % 360.0
    end

    def set(which, degrees)
      degrees %= 360.0
      if which == 'true'
        model.shadow_info['NorthAngle'] = degrees
      else
        model.set_attribute(Builder::DICT, 'project_north', degrees)
      end
    end

    # "12.5", "-3" and "N 12 30 E" are all fine.
    def read(text)
      number = SurveyMath.number(text)
      return number if number
      SurveyMath.parse_bearing(text)
    rescue ArgumentError
      raise ArgumentError, "Not a direction: #{text}. Type degrees, such as 12.5, or a bearing, such as N 12 30 E."
    end

    def text(which)
      SurveyMath.format_bearing(angle(which))
    end

    def scene(which)
      model.pages.find { |page| page.name == SCENES[which] }
    end

    # Makes the scene, or turns the one that is there.
    def save_scene(which)
      view = model.active_view
      before = camera_of(view)
      show(which)
      page = scene(which)
      if page
        page.update(1) # only the camera: what the scene shows stays as it was set
      else
        page = model.pages.add(SCENES[which], 1)
      end
      view.camera = before
      page
    end

    def camera_of(view)
      c = view.camera
      copy = Sketchup::Camera.new(c.eye, c.target, c.up, c.perspective?)
      c.perspective? ? copy.fov = c.fov : copy.height = c.height
      copy
    end

    # Looks down on everything with a north upwards, without perspective.
    def show(which)
      view = model.active_view
      a = angle(which) * Math::PI / 180.0
      up = Geom::Vector3d.new(Math.sin(a), Math.cos(a), 0)
      box = model.bounds
      middle = box.empty? ? ORIGIN : box.center
      high = [box.empty? ? 0.0 : box.depth.to_f, 1000.0].max * 4 + 10_000.0
      camera = Sketchup::Camera.new(middle.offset(Z_AXIS, high), middle, up, false)
      camera.height = height_for(box, a, view)
      view.camera = camera
    end

    # Height of the picture in which the whole model fits, with a margin.
    def height_for(box, turn, view)
      return 100.0 * Builder::M if box.empty?
      w = box.width.to_f
      d = box.height.to_f
      wide = (w * Math.cos(turn)).abs + (d * Math.sin(turn)).abs
      tall = (w * Math.sin(turn)).abs + (d * Math.cos(turn)).abs
      shape = [view.vpwidth.to_f / [view.vpheight, 1].max, 0.1].max
      [tall, wide / shape, 1.0].max * 1.1
    end
  end
end
