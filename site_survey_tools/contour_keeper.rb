# encoding: UTF-8
# frozen_string_literal: true

module SiteSurveyTools
  # Contours are a group of their own, since a group with groups inside is not a
  # solid. This keeps them with their toposolid when it is moved, copied or
  # deleted with SketchUp's own tools. The change joins that same undo step.
  module ContourKeeper
    # Called after every finished change to a model.
    class Watcher < Sketchup::ModelObserver
      def onTransactionCommit(model)
        Quick.look_again
        ContourKeeper.check_soon(model)
        Dialog.context_changed
      end

      # What was moved inside a group shows once the group is closed.
      def onActivePathChanged(model)
        Quick.look_again
        ContourKeeper.check_soon(model)
        Quick.opened(model)
      rescue StandardError => e # a hint, never in the way
        puts "SiteSurveyTools: opened: #{e.message}" if Dialog.debug
      end

      # The window shows areas and volumes that these change as well.
      def onTransactionUndo(_model)
        Quick.look_again
        Dialog.context_changed
      end

      def onTransactionRedo(_model)
        Quick.look_again
        Dialog.context_changed
      end
    end

    # Follows the user to other models.
    class Opener < Sketchup::AppObserver
      %i[onNewModel onOpenModel].each do |event|
        define_method(event) { |model| ContourKeeper.watch(model) }
      end
    end

    module_function

    def start
      Sketchup.add_observer(@opener = Opener.new)
      model = Sketchup.active_model
      watch(model) if model
    end

    def watch(model)
      Quick.look_again
      @watcher ||= Watcher.new
      model.remove_observer(@watcher)
      model.add_observer(@watcher)
    end

    # Observers may not change the model themselves, so it waits a moment.
    def check_soon(model)
      return if @busy || @waiting
      @waiting = true
      UI.start_timer(0, false) do
        @waiting = false
        begin
          Partners.join
          check(model) if model.valid?
        rescue StandardError => e
          puts "SiteSurveyTools: contours: #{e.class}: #{e.message}" if Dialog.debug
        end
      end
    end

    def check(model)
      # Not only where the user is working: toposolids are at the top.
      groups = model.entities.grep(Sketchup::Group) # rubocop:disable SketchupSuggestions/ModelEntities
      grounds = groups.select { |g| read(g, 'kind') == 'toposolid' }
      # Ground first: it may move or change, and its contours with it.
      apply(model, 'Follow Property Line', grounds.map { |g| Follow.job_for(g) }.compact + twins(groups))
      check_bearings(model, groups)
      check_lots(groups)
      check_labels(model)
      check_sheets(model)
      contours = model.entities.grep(Sketchup::Group).select { |g| read(g, 'owner_pid') } # rubocop:disable SketchupSuggestions/ModelEntities
      return if contours.empty?
      jobs = grounds.select { |g| read(g, 'contours_pid') }.map { |g| job_for(g, contours) }.compact
      apply(model, 'Contours', jobs + orphans(model, contours))
    end

    # Lines that were turned, scaled or mirrored get the bearings and lengths they have now.
    def check_bearings(model, groups)
      return if model.active_path
      lines = groups.select { |g| g.valid? && read(g, 'laid') } + groups.select { |g| g.valid? && Builder.subdivision_box(g) }.flat_map { |box| Builder.lots_in(box) }
      lines = lines.reject { |g| Builder.laid_right?(g) }
      apply(model, 'Bearings', lines.map { |g| -> { lay_again(g) } })
    end

    # A lot that was deleted by hand leaves a hole: then the window asks, once, who gets
    # the land. Undo brings the lot back as well.
    def check_lots(groups)
      @asked ||= {}
      groups.select { |g| g.valid? && Builder.subdivision_box(g) }.each do |box|
        text = read(box, 'plan')
        next unless text
        there = Builder.lots_in(box).map { |l| Builder.lot_data(l)['index'] }
        gone = there.empty? ? [] : Slices.numbers(JSON.parse(text)) - there
        key = box.persistent_id
        next @asked.delete(key) if gone.empty?
        next if @asked[key] == gone
        @asked[key] = gone
        return Actions.ask_deleted(box, gone)
      end
    end

    def lay_again(line)
      Looks.redraw_line(line, Looks.of(line))
    rescue ArgumentError # squeezed flat, for example: leave it, and do not try each time
      line.set_attribute(Builder::DICT, 'laid', JSON.generate(Builder.way_of(Builder.world_of(line))))
    end

    # Arrows of coordinate labels stay on their points. Inside an open group, places
    # read differently: then it waits.
    def check_labels(model)
      return if model.active_path
      labels = Labels.all
      jobs = labels.map { |g| Labels.safely { Labels.job_for(g, labels) } }.compact
      apply(model, 'Coordinate Labels', jobs.map { |job| -> { Labels.safely(&job) } })
    end

    # Tables, setback lines and easements are drawn from the lots, so they follow them.
    def check_sheets(model)
      return if model.active_path
      groups = model.entities.grep(Sketchup::Group) # rubocop:disable SketchupSuggestions/ModelEntities
      jobs = groups.select { |g| Zones.zone?(g) }.map { |g| Zones.job_for(g) } + groups.select { |g| LotTable.table?(g) }.map { |g| LotTable.job_for(g) }
      apply(model, 'Lot Table and Setbacks', jobs.compact)
    end

    # A copied subdivision becomes one of its own.
    def twins(groups)
      seen = {}
      groups.select { |g| Builder.subdivision_box(g) }.map do |box|
        id = read(box, 'id')
        next (seen[id] = true) && nil unless seen[id]
        -> { Builder.own_id(box) }
      end.compact
    end

    # Does jobs as part of the step before.
    def apply(model, name, jobs)
      return if jobs.empty?
      @busy = true
      Looks.look_again
      begin
        model.start_operation(name, true, false, true)
        jobs.each(&:call)
        model.commit_operation
      rescue StandardError
        model.abort_operation
        raise
      ensure
        @busy = false
      end
    end

    def read(entity, key)
      entity.get_attribute(Builder::DICT, key)
    end

    # What has to be done for one toposolid, or nil.
    def job_for(ground, contours)
      own = contours.find { |c| c.persistent_id == read(ground, 'contours_pid') }
      return nil unless own # taken away on purpose
      if read(own, 'owner_pid') != ground.persistent_id
        # A copy. Its contours were either copied along with it, or not.
        along = contours.find { |c| c != own && read(c, 'owner_pid') == read(own, 'owner_pid') && same?(c, ground) }
        return -> { adopt(ground, along || copy_of(own)) }
      end
      at = read(own, 'at')
      at = at ? JSON.parse(at) : own.transformation.to_a
      return nil if close?(at, ground.transformation.to_a)
      -> { follow(ground, own, at) }
    end

    # Group#copy leaves out the name, the tag and the data of a group.
    def copy_of(contours)
      made = contours.copy
      made.name = contours.name
      made.layer = contours.layer
      Looks.store(made, Looks.of(contours))
      made
    end

    def adopt(ground, own)
      ground.set_attribute(Builder::DICT, 'contours_pid', own.persistent_id)
      own.set_attribute(Builder::DICT, 'owner_pid', ground.persistent_id)
      follow(ground, own, nil)
    end

    def follow(ground, own, at)
      data = Builder.topo_data(ground)
      # Raised, lowered or tilted ground crosses the round elevations elsewhere.
      # Cut ground gets them with Update cuts.
      if (data['voids'] || []).empty? && !(at && level?(at, ground.transformation.to_a))
        return Builder.replace_contours(ground, data)
      end
      own.transformation = ground.transformation
      Builder.mark_place(own, ground)
    end

    # Contours of a toposolid that was deleted. When it was exploded or made into
    # a component, its remains are selected, and the contours stay.
    def orphans(model, contours)
      return [] unless model.selection.empty?
      lost = contours.select do |c|
        owner = model.find_entity_by_persistent_id(read(c, 'owner_pid'))
        owner.nil? || !owner.valid?
      end
      lost.map { |c| -> { c.erase! } }
    end

    def same?(a, b)
      close?(a.transformation.to_a, b.transformation.to_a)
    end

    def close?(a, b)
      a.zip(b).all? { |x, y| (x - y).abs < 1e-6 }
    end

    # Whether heights stay the same between two places.
    def level?(a, b)
      return close?(a, b) unless a.size == 16 && b.size == 16
      [2, 6, 10, 14].all? { |i| (a[i] - b[i]).abs < 1e-6 }
    end
  end
end
